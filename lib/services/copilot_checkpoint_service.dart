import 'dart:io';

import '../models/copilot_models.dart';
import 'git_service.dart';

/// Cambio detectado al comparar el working tree actual contra un checkpoint.
class CopilotCheckpointFileChange {
  /// Ruta relativa dentro del repositorio (separada por `/`).
  final String relativePath;

  /// Tipo de cambio que se aplicará al restaurar:
  /// - `restore`: restaurar archivo modificado o eliminado
  /// - `delete`: eliminar archivo nuevo creado después del checkpoint
  final String action;

  const CopilotCheckpointFileChange({
    required this.relativePath,
    required this.action,
  });
}

/// Resultado del preview antes de restaurar un checkpoint.
class CopilotCheckpointDiffPreview {
  final bool available;
  final List<CopilotCheckpointFileChange> changes;
  final String? warning;

  const CopilotCheckpointDiffPreview({
    required this.available,
    this.changes = const <CopilotCheckpointFileChange>[],
    this.warning,
  });

  bool get hasChanges => changes.isNotEmpty;
}

/// Resultado de restaurar un checkpoint Git.
class CopilotCheckpointRestoreResult {
  final bool success;
  final int restoredFiles;
  final int deletedFiles;
  final String? error;

  const CopilotCheckpointRestoreResult({
    required this.success,
    this.restoredFiles = 0,
    this.deletedFiles = 0,
    this.error,
  });

  int get totalChanged => restoredFiles + deletedFiles;
}

/// Tipo de participación de un archivo trabajado durante la conversación.
enum CopilotWorkedFileKind { created, modified, deleted, referenced }

/// Archivo o script trabajado / referenciado durante el chat de Copilot.
class CopilotWorkedFile {
  final String relativePath;
  final String absolutePath;
  final String fileName;
  final CopilotWorkedFileKind kind;
  final bool existsOnDisk;
  final bool isScript;
  final CopilotTurnCheckpoint? checkpoint;

  const CopilotWorkedFile({
    required this.relativePath,
    required this.absolutePath,
    required this.fileName,
    required this.kind,
    required this.existsOnDisk,
    required this.isScript,
    this.checkpoint,
  });

  bool get canPreview =>
      existsOnDisk ||
      (kind == CopilotWorkedFileKind.deleted && checkpoint != null);

  int get sortOrder => switch (kind) {
    CopilotWorkedFileKind.created => 0,
    CopilotWorkedFileKind.modified => 1,
    CopilotWorkedFileKind.deleted => 2,
    CopilotWorkedFileKind.referenced => 3,
  };
}

/// Servicio de checkpoints Git no invasivos para el chat de Copilot.
///
/// Usa un archivo temporal `GIT_INDEX_FILE` + `git write-tree` + `git commit-tree`
/// y almacena el snapshot bajo `refs/copilot-checkpoints/wi_<id>/<msgId>`.
/// De esta forma nunca modifica `HEAD`, la rama activa, el staging real del
/// usuario ni `git stash list`.
class CopilotCheckpointService {
  CopilotCheckpointService._();

  static final CopilotCheckpointService instance = CopilotCheckpointService._();

  static const Duration _defaultTimeout = Duration(seconds: 6);
  static const String _refsPrefix = 'refs/copilot-checkpoints';

  static String _sanitizeRefSegment(String raw) {
    final cleaned = raw.trim().replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return cleaned.isEmpty ? 'msg' : cleaned;
  }

  static String buildRefName(int workItemId, String messageId) {
    return '$_refsPrefix/wi_$workItemId/${_sanitizeRefSegment(messageId)}';
  }

  static String _normalizeRelPath(String raw) {
    var p = raw.trim().replaceAll('\\', '/');
    if (p.startsWith('"') && p.endsWith('"') && p.length >= 2) {
      p = p.substring(1, p.length - 1);
    }
    while (p.startsWith('./')) {
      p = p.substring(2);
    }
    return p;
  }

  static List<String> _splitLines(String stdout) {
    return stdout
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
  }

  static Future<String?> _resolveGitTopLevel(String workingDirectory) async {
    final trimmed = workingDirectory.trim();
    if (trimmed.isEmpty) return null;
    final dir = Directory(trimmed);
    if (!dir.existsSync()) return null;

    // Verificación rápida síncrona de `.git` en el directorio o ancestros
    // antes de lanzar un subproceso `git` (evita spawn innecesario en carpetas
    // temporales que no son repositorios Git).
    if (!_hasGitMarkerInAncestors(dir)) return null;

    final git = GitService(workingDirectory: dir.path);
    final res = await git.runGit(
      const <String>['rev-parse', '--show-toplevel'],
      timeout: _defaultTimeout,
      description: 'Verificar repositorio Git para checkpoint de Copilot',
    );
    if (!res.isSuccess) return null;
    final top = res.stdout.trim();
    if (top.isEmpty) return null;
    final topDir = Directory(top);
    return topDir.existsSync() ? topDir.path : null;
  }

  static bool _hasGitMarkerInAncestors(Directory start) {
    var current = start.absolute;
    for (var depth = 0; depth < 12; depth++) {
      if (GitService.hasDotGitSync(current.path)) {
        return true;
      }
      final parent = current.parent;
      if (parent.path == current.path) break;
      current = parent;
    }
    return false;
  }

  /// Captura un snapshot completo del working tree (rastreados + untracked no
  /// ignorados) sin alterar `HEAD`, el índice real ni el stash del usuario.
  Future<CopilotTurnCheckpoint?> captureCheckpoint({
    required String workingDirectory,
    required int workItemId,
    required String messageId,
  }) async {
    File? tempIndexFile;
    try {
      final repoRoot = await _resolveGitTopLevel(workingDirectory);
      if (repoRoot == null) return null;

      final git = GitService(workingDirectory: repoRoot);
      final branch = await git.getCurrentBranch();
      final statusRes = await git.runGit(
        const <String>['status', '--porcelain'],
        timeout: _defaultTimeout,
        description: 'Verificar estado de trabajo antes de checkpoint',
      );
      final hadUncommitted =
          statusRes.isSuccess && statusRes.stdout.trim().isNotEmpty;

      final tempName =
          'copilot_chk_${workItemId}_${DateTime.now().microsecondsSinceEpoch}.idx';
      tempIndexFile = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}$tempName',
      );
      // Asegurarnos de que el índice temporal no exista antes de `git add -A`.
      if (tempIndexFile.existsSync()) {
        tempIndexFile.deleteSync();
      }
      final env = <String, String>{'GIT_INDEX_FILE': tempIndexFile.path};

      final addRes = await git.runGit(
        const <String>['add', '-A'],
        environment: env,
        timeout: _defaultTimeout,
        description: 'Indexar working tree en índice temporal de checkpoint',
      );
      if (!addRes.isSuccess) return null;

      final writeTreeRes = await git.runGit(
        const <String>['write-tree'],
        environment: env,
        timeout: _defaultTimeout,
        description: 'Escribir árbol de checkpoint de Copilot',
      );
      if (!writeTreeRes.isSuccess) return null;
      final treeHash = writeTreeRes.stdout.trim();
      if (treeHash.isEmpty) return null;

      // Resolver HEAD si existe (para encadenar el commit de snapshot).
      final headRes = await git.runGit(const <String>[
        'rev-parse',
        '--verify',
        'HEAD',
      ], timeout: _defaultTimeout);
      final parentHash = headRes.isSuccess ? headRes.stdout.trim() : '';

      final commitArgs = <String>[
        'commit-tree',
        treeHash,
        if (parentHash.isNotEmpty) ...<String>['-p', parentHash],
        '-m',
        'copilot-checkpoint wi#$workItemId $messageId',
      ];
      final commitRes = await git.runGit(
        commitArgs,
        timeout: _defaultTimeout,
        description: 'Crear commit de checkpoint de Copilot',
      );
      if (!commitRes.isSuccess) return null;
      final commitHash = commitRes.stdout.trim();
      if (commitHash.isEmpty) return null;

      final refName = buildRefName(workItemId, messageId);
      final updateRefRes = await git.runGit(
        <String>['update-ref', refName, commitHash],
        timeout: _defaultTimeout,
        description: 'Guardar referencia de checkpoint de Copilot',
      );
      if (!updateRefRes.isSuccess) return null;

      return CopilotTurnCheckpoint(
        gitRepoPath: repoRoot,
        commitHash: commitHash,
        refName: refName,
        branchName: branch,
        capturedAt: DateTime.now(),
        hadUncommittedChanges: hadUncommitted,
      );
    } catch (_) {
      return null;
    } finally {
      if (tempIndexFile != null && tempIndexFile.existsSync()) {
        try {
          tempIndexFile.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// Calcula la lista de archivos que cambiarían al restaurar [checkpoint].
  Future<CopilotCheckpointDiffPreview> previewRestoreDiff({
    required CopilotTurnCheckpoint checkpoint,
  }) async {
    File? tempIndexFile;
    try {
      final repoDir = Directory(checkpoint.gitRepoPath);
      if (!repoDir.existsSync()) {
        return const CopilotCheckpointDiffPreview(
          available: false,
          warning: 'La carpeta del repositorio del checkpoint ya no existe.',
        );
      }

      final git = GitService(workingDirectory: repoDir.path);
      final verifyRes = await git.runGit(<String>[
        'cat-file',
        '-t',
        checkpoint.commitHash,
      ], timeout: _defaultTimeout);
      if (!verifyRes.isSuccess || verifyRes.stdout.trim() != 'commit') {
        return const CopilotCheckpointDiffPreview(
          available: false,
          warning: 'El snapshot Git del checkpoint ya no está disponible.',
        );
      }

      // Capturar un árbol temporal del estado actual (incluyendo untracked)
      // para compararlo de forma exacta contra el árbol del checkpoint.
      final tempName =
          'copilot_diff_${DateTime.now().microsecondsSinceEpoch}.idx';
      tempIndexFile = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}$tempName',
      );
      if (tempIndexFile.existsSync()) {
        tempIndexFile.deleteSync();
      }
      final env = <String, String>{'GIT_INDEX_FILE': tempIndexFile.path};

      final addRes = await git.runGit(
        const <String>['add', '-A'],
        environment: env,
        timeout: _defaultTimeout,
      );
      if (!addRes.isSuccess) {
        return CopilotCheckpointDiffPreview(
          available: false,
          warning: 'No se pudo inspeccionar el estado actual del repositorio.',
        );
      }

      final currentTreeRes = await git.runGit(
        const <String>['write-tree'],
        environment: env,
        timeout: _defaultTimeout,
      );
      if (!currentTreeRes.isSuccess) {
        return const CopilotCheckpointDiffPreview(
          available: false,
          warning: 'No se pudo calcular el árbol actual del repositorio.',
        );
      }
      final currentTree = currentTreeRes.stdout.trim();

      // `diff-tree checkpoint -> current`:
      // - A (agregado después del checkpoint) -> al restaurar se eliminará (`delete`)
      // - M / D / T / R -> al restaurar se restaurará (`restore`)
      // Nota: resolvemos el tree hash primero para evitar el carácter `^`
      // (escape de cmd.exe cuando `Process.start(..., runInShell: true)` corre en Windows).
      final cpTreeRes = await git.runGit(<String>[
        'rev-parse',
        '${checkpoint.commitHash}:',
      ], timeout: _defaultTimeout);
      if (!cpTreeRes.isSuccess || cpTreeRes.stdout.trim().isEmpty) {
        return const CopilotCheckpointDiffPreview(
          available: false,
          warning: 'No se pudo resolver el árbol del checkpoint.',
        );
      }
      final checkpointTree = cpTreeRes.stdout.trim();

      final diffRes = await git.runGit(<String>[
        '-c',
        'core.quotepath=false',
        'diff-tree',
        '-r',
        '--name-status',
        '--no-renames',
        checkpointTree,
        currentTree,
      ], timeout: _defaultTimeout);
      if (!diffRes.isSuccess) {
        return const CopilotCheckpointDiffPreview(
          available: false,
          warning: 'No se pudo comparar el checkpoint contra el estado actual.',
        );
      }

      final changes = <CopilotCheckpointFileChange>[];
      for (final line in _splitLines(diffRes.stdout)) {
        final tabIdx = line.indexOf('\t');
        if (tabIdx <= 0 || tabIdx + 1 >= line.length) continue;
        final status = line.substring(0, tabIdx).trim();
        final relPath = _normalizeRelPath(line.substring(tabIdx + 1));
        if (relPath.isEmpty) continue;
        changes.add(
          CopilotCheckpointFileChange(
            relativePath: relPath,
            action: status.startsWith('A') ? 'delete' : 'restore',
          ),
        );
      }

      return CopilotCheckpointDiffPreview(
        available: true,
        changes: List<CopilotCheckpointFileChange>.unmodifiable(changes),
      );
    } catch (e) {
      return CopilotCheckpointDiffPreview(
        available: false,
        warning: 'Error al inspeccionar cambios del checkpoint: $e',
      );
    } finally {
      if (tempIndexFile != null && tempIndexFile.existsSync()) {
        try {
          tempIndexFile.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// Restaura el working tree exactamente al estado capturado en [checkpoint],
  /// preservando archivos ignorados por `.gitignore` y sin mover `HEAD`.
  Future<CopilotCheckpointRestoreResult> restoreCheckpoint({
    required CopilotTurnCheckpoint checkpoint,
  }) async {
    try {
      final preview = await previewRestoreDiff(checkpoint: checkpoint);
      if (!preview.available) {
        return CopilotCheckpointRestoreResult(
          success: false,
          error: preview.warning ?? 'Checkpoint no disponible.',
        );
      }
      if (!preview.hasChanges) {
        return const CopilotCheckpointRestoreResult(success: true);
      }

      final repoDir = Directory(checkpoint.gitRepoPath);
      final git = GitService(workingDirectory: repoDir.path);

      final toRestore = preview.changes
          .where((c) => c.action == 'restore')
          .map((c) => c.relativePath)
          .toList(growable: false);
      final toDelete = preview.changes
          .where((c) => c.action == 'delete')
          .map((c) => c.relativePath)
          .toList(growable: false);

      // 1. Restaurar archivos modificados o eliminados desde el árbol del checkpoint
      //    usando un índice temporal para no alterar el staging real del usuario.
      if (toRestore.isNotEmpty) {
        File? tempIndexFile;
        try {
          final tempName =
              'copilot_restore_${DateTime.now().microsecondsSinceEpoch}.idx';
          tempIndexFile = File(
            '${Directory.systemTemp.path}${Platform.pathSeparator}$tempName',
          );
          if (tempIndexFile.existsSync()) {
            tempIndexFile.deleteSync();
          }
          final env = <String, String>{'GIT_INDEX_FILE': tempIndexFile.path};

          final readTreeRes = await git.runGit(
            <String>['read-tree', checkpoint.commitHash],
            environment: env,
            timeout: _defaultTimeout,
          );
          if (!readTreeRes.isSuccess) {
            return CopilotCheckpointRestoreResult(
              success: false,
              error:
                  'No se pudo leer el árbol del checkpoint: ${readTreeRes.stderr.trim()}',
            );
          }

          // Restaurar en lotes para evitar límites de longitud de argumentos en Windows.
          const batchSize = 50;
          for (var i = 0; i < toRestore.length; i += batchSize) {
            final end = (i + batchSize < toRestore.length)
                ? i + batchSize
                : toRestore.length;
            final batch = toRestore.sublist(i, end);
            final checkoutRes = await git.runGit(
              <String>['checkout-index', '-f', '--', ...batch],
              environment: env,
              timeout: _defaultTimeout,
            );
            if (!checkoutRes.isSuccess) {
              return CopilotCheckpointRestoreResult(
                success: false,
                error:
                    'Error restaurando archivos del checkpoint: ${checkoutRes.stderr.trim()}',
              );
            }
          }
        } finally {
          if (tempIndexFile != null && tempIndexFile.existsSync()) {
            try {
              tempIndexFile.deleteSync();
            } catch (_) {}
          }
        }
      }

      // 2. Eliminar archivos nuevos creados después del checkpoint (no ignorados).
      var deletedCount = 0;
      for (final relPath in toDelete) {
        final fullPath =
            '${repoDir.path}${Platform.pathSeparator}${relPath.replaceAll('/', Platform.pathSeparator)}';
        final entityType = FileSystemEntity.typeSync(
          fullPath,
          followLinks: false,
        );
        if (entityType == FileSystemEntityType.file ||
            entityType == FileSystemEntityType.link) {
          File(fullPath).deleteSync();
          deletedCount++;
          _pruneEmptyParentDirs(File(fullPath).parent, repoDir);
        }
      }

      return CopilotCheckpointRestoreResult(
        success: true,
        restoredFiles: toRestore.length,
        deletedFiles: deletedCount,
      );
    } catch (e) {
      return CopilotCheckpointRestoreResult(
        success: false,
        error: 'Error al restaurar el checkpoint: $e',
      );
    }
  }

  static void _pruneEmptyParentDirs(Directory dir, Directory repoRoot) {
    try {
      final rootNorm = repoRoot.absolute.path.toLowerCase();
      var current = dir.absolute;
      while (current.path.toLowerCase() != rootNorm &&
          current.path.toLowerCase().startsWith(rootNorm)) {
        if (!current.existsSync()) break;
        if (current.listSync().isNotEmpty) break;
        current.deleteSync();
        current = current.parent;
      }
    } catch (_) {}
  }

  /// Elimina referencias de checkpoints de [workItemId] que ya no pertenecen a
  /// [keepMessageIds]. Si [keepMessageIds] es nulo o vacío, limpia todas las
  /// referencias del Work Item.
  Future<void> cleanupCheckpoints({
    required String workingDirectory,
    required int workItemId,
    Iterable<String>? keepMessageIds,
  }) async {
    try {
      final repoRoot = await _resolveGitTopLevel(workingDirectory);
      if (repoRoot == null) return;

      final git = GitService(workingDirectory: repoRoot);
      final prefix = '$_refsPrefix/wi_$workItemId/';
      final listRes = await git.runGit(<String>[
        'for-each-ref',
        '--format=%(refname)',
        prefix,
      ], timeout: _defaultTimeout);
      if (!listRes.isSuccess) return;

      final keepRefs = <String>{
        if (keepMessageIds != null)
          for (final id in keepMessageIds) buildRefName(workItemId, id),
      };

      for (final ref in _splitLines(listRes.stdout)) {
        if (!keepRefs.contains(ref)) {
          await git.runGit(<String>[
            'update-ref',
            '-d',
            ref,
          ], timeout: _defaultTimeout);
        }
      }
    } catch (_) {
      // Limpieza best-effort, nunca bloquea el flujo del usuario.
    }
  }

  /// Detecta pasos de actividad en los mensajes descartados que posiblemente
  /// realizaron mutaciones en base de datos / Oracle / MCP externos (que no
  /// pueden revertirse mediante Git).
  static List<String> detectDbMutationSteps(
    List<CopilotChatMessage> discardedMessages,
  ) {
    final mutationPattern = RegExp(
      r'\b(insert|update|delete|merge|alter|create|drop|truncate|commit|compile|deploy|actualizar|crear|eliminar|ejecutar_dml|ejecutar_sql|cambiar_estado|agregar_comentario|sql_run|sqlcl_run|write)\b',
      caseSensitive: false,
    );
    final dbOrExternalServerPattern = RegExp(
      r'(sqlcl|sirweb|oracle|azure[_-]?devops|database|db)',
      caseSensitive: false,
    );
    final readOnlyToolPattern = RegExp(
      r'\b(select|read|get|list|search|buscar|consultar|ver|describe|schema_information|connections_list)\b',
      caseSensitive: false,
    );

    final detected = <String>{};
    for (final msg in discardedMessages) {
      for (final step in msg.activitySteps) {
        if (step.kind != CopilotActivityKind.mcpCall &&
            step.kind != CopilotActivityKind.toolCall) {
          continue;
        }
        final server = (step.serverName ?? '').trim();
        final tool = (step.toolName ?? '').trim();
        final title = step.title.trim();
        final detail = (step.detail ?? '').trim();
        final combined = '$server $tool $title $detail';

        final isDbOrExternal =
            step.kind == CopilotActivityKind.mcpCall ||
            dbOrExternalServerPattern.hasMatch(combined);
        if (!isDbOrExternal) continue;

        final hasMutation = mutationPattern.hasMatch(combined);
        final looksPurelyReadOnly =
            readOnlyToolPattern.hasMatch(tool) && !hasMutation;
        if (hasMutation && !looksPurelyReadOnly) {
          final label = tool.isNotEmpty
              ? (server.isNotEmpty ? '$server · $tool' : tool)
              : title;
          if (label.isNotEmpty) {
            detected.add(label);
          }
        }
      }
    }
    return detected.toList(growable: false);
  }

  static const Set<String> _scriptExtensions = <String>{
    'sql',
    'pls',
    'pkb',
    'pks',
    'ps1',
    'bat',
    'cmd',
    'sh',
    'py',
    'js',
    'ts',
    'dart',
    'cs',
    'java',
  };

  static const Set<String> _knownFileExtensions = <String>{
    ..._scriptExtensions,
    'md',
    'markdown',
    'txt',
    'yaml',
    'yml',
    'json',
    'xml',
    'csv',
    'log',
    'html',
    'htm',
    'css',
    'ini',
    'cfg',
    'conf',
    'properties',
    'tsx',
    'jsx',
    'rb',
    'go',
    'rs',
    'c',
    'cpp',
    'h',
    'pdf',
    'png',
    'jpg',
    'jpeg',
    'gif',
    'webp',
  };

  static String _extractFileName(String path) {
    final norm = path.replaceAll('\\', '/');
    final slash = norm.lastIndexOf('/');
    return slash >= 0 ? norm.substring(slash + 1) : norm;
  }

  static String _extractExtension(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot <= 0 || dot + 1 >= fileName.length) return '';
    return fileName.substring(dot + 1).toLowerCase();
  }

  static bool isScriptFileName(String fileName) {
    return _scriptExtensions.contains(_extractExtension(fileName));
  }

  /// Lee el contenido de [relativePath] tal como existía en [checkpoint].
  /// Retorna `''` si el archivo no existía en el checkpoint o no pudo leerse.
  Future<String> readFileAtCheckpoint({
    required CopilotTurnCheckpoint checkpoint,
    required String relativePath,
  }) async {
    try {
      final repoDir = Directory(checkpoint.gitRepoPath);
      if (!repoDir.existsSync()) return '';
      final git = GitService(workingDirectory: repoDir.path);
      final cleanRel = _normalizeRelPath(relativePath);
      if (cleanRel.isEmpty) return '';
      final res = await git.runGit(<String>[
        'show',
        '${checkpoint.commitHash}:$cleanRel',
      ], timeout: _defaultTimeout);
      if (!res.isSuccess) return '';
      return res.stdout;
    } catch (_) {
      return '';
    }
  }

  /// Recopila todos los archivos y scripts trabajados durante la conversación:
  /// 1. Cambios reales en disco (creados, modificados, eliminados) comparando
  ///    el primer checkpoint Git válido de la conversación contra el estado actual.
  /// 2. Rutas de archivos/scripts existentes en disco mencionadas en el texto
  ///    de los mensajes o en `activitySteps`.
  Future<List<CopilotWorkedFile>> collectWorkedFiles({
    required List<CopilotChatMessage> messages,
    required String workingDirectory,
  }) async {
    if (messages.isEmpty) return const <CopilotWorkedFile>[];

    final byNormalizedAbs = <String, CopilotWorkedFile>{};

    // 1. Fuente Git: primer checkpoint válido de la conversación.
    CopilotTurnCheckpoint? baselineCheckpoint;
    for (final msg in messages) {
      final cp = msg.checkpoint;
      if (cp != null && cp.isValid) {
        baselineCheckpoint = cp;
        break;
      }
    }

    String effectiveBaseDir = workingDirectory.trim();
    if (baselineCheckpoint != null) {
      final cpDir = Directory(baselineCheckpoint.gitRepoPath);
      if (cpDir.existsSync()) {
        effectiveBaseDir = cpDir.path;
        final diff = await previewRestoreDiff(checkpoint: baselineCheckpoint);
        if (diff.available) {
          for (final ch in diff.changes) {
            final absPath =
                '${cpDir.path}${Platform.pathSeparator}${ch.relativePath.replaceAll('/', Platform.pathSeparator)}';
            final exists = File(absPath).existsSync();
            final kind = switch (ch.action) {
              'delete' => CopilotWorkedFileKind.created,
              _ =>
                exists
                    ? CopilotWorkedFileKind.modified
                    : CopilotWorkedFileKind.deleted,
            };
            final fileName = _extractFileName(ch.relativePath);
            final key = File(absPath).absolute.path.toLowerCase();
            byNormalizedAbs[key] = CopilotWorkedFile(
              relativePath: ch.relativePath,
              absolutePath: File(absPath).absolute.path,
              fileName: fileName,
              kind: kind,
              existsOnDisk: exists,
              isScript: isScriptFileName(fileName),
              checkpoint: baselineCheckpoint,
            );
          }
        }
      }
    }

    // 2. Fuente menciones en mensajes y `activitySteps`.
    final baseDir = effectiveBaseDir.isNotEmpty
        ? Directory(effectiveBaseDir).absolute
        : Directory.current.absolute;
    final basePathLower = baseDir.path.toLowerCase();

    final candidateTexts = <String>[];
    for (final msg in messages) {
      if (msg.content.trim().isNotEmpty) {
        candidateTexts.add(msg.content);
      }
      for (final step in msg.activitySteps) {
        if (step.title.trim().isNotEmpty) {
          candidateTexts.add(step.title);
        }
        if ((step.detail ?? '').trim().isNotEmpty) {
          candidateTexts.add(step.detail!);
        }
      }
    }

    final extPattern = _knownFileExtensions.join('|');
    // Rutas absolutas Windows (C:\... o C:/...) o relativas (dir/archivo.ext o archivo.ext).
    final pathRegex = RegExp(
      '(?:[A-Za-z]:[\\\\/][^\\s`"\'<>|*?:]+\\.(?:$extPattern))'
      '|(?:(?<![A-Za-z0-9_.:/\\\\-])(?:[A-Za-z0-9_.-]+[\\\\/])*[A-Za-z0-9_.-]+\\.(?:$extPattern))',
      caseSensitive: false,
    );

    for (final text in candidateTexts) {
      for (final match in pathRegex.allMatches(text)) {
        final raw = match.group(0);
        if (raw == null || raw.isEmpty) continue;

        // Ignorar URLs (http://, https://, file://).
        final startIdx = match.start;
        if (startIdx >= 3) {
          final prefixStart = startIdx >= 10 ? startIdx - 10 : 0;
          final before = text.substring(prefixStart, startIdx).toLowerCase();
          if (before.contains('http://') ||
              before.contains('https://') ||
              before.contains('://')) {
            continue;
          }
        }

        final cleaned = raw
            .replaceAll(RegExp(r'^[`"\(\[\{]+'), '')
            .replaceAll(RegExp(r'[`"\)\]\}\.,;:]+$'), '')
            .trim();
        if (cleaned.isEmpty) continue;

        final isWinAbs = RegExp(r'^[A-Za-z]:[\\/]').hasMatch(cleaned);
        final File candidateFile;
        if (isWinAbs) {
          candidateFile = File(cleaned.replaceAll('/', Platform.pathSeparator));
        } else {
          final relNorm = _normalizeRelPath(cleaned);
          if (relNorm.isEmpty || relNorm.startsWith('..')) continue;
          candidateFile = File(
            '${baseDir.path}${Platform.pathSeparator}${relNorm.replaceAll('/', Platform.pathSeparator)}',
          );
        }

        if (!candidateFile.existsSync()) continue;

        final absPath = candidateFile.absolute.path;
        final key = absPath.toLowerCase();
        if (byNormalizedAbs.containsKey(key)) continue;

        String relDisplay;
        if (key.startsWith('$basePathLower${Platform.pathSeparator}') ||
            key.startsWith('$basePathLower/')) {
          relDisplay = _normalizeRelPath(
            absPath.substring(baseDir.path.length + 1),
          );
        } else {
          relDisplay = absPath;
        }
        final fileName = _extractFileName(absPath);
        byNormalizedAbs[key] = CopilotWorkedFile(
          relativePath: relDisplay,
          absolutePath: absPath,
          fileName: fileName,
          kind: CopilotWorkedFileKind.referenced,
          existsOnDisk: true,
          isScript: isScriptFileName(fileName),
          checkpoint: baselineCheckpoint,
        );
      }
    }

    final result = byNormalizedAbs.values.toList()
      ..sort((a, b) {
        final byKind = a.sortOrder.compareTo(b.sortOrder);
        if (byKind != 0) return byKind;
        return a.relativePath.toLowerCase().compareTo(
          b.relativePath.toLowerCase(),
        );
      });
    return List<CopilotWorkedFile>.unmodifiable(result);
  }

  /// Elimina de forma best-effort archivos temporales de índice Git
  /// (`copilot_chk_*.idx` y `copilot_diff_*.idx`) antiguos en `systemTemp`.
  Future<int> cleanupOrphanedTempIndexFiles({
    Duration maxAge = const Duration(hours: 1),
  }) async {
    final cutoff = DateTime.now().subtract(maxAge);
    var removed = 0;
    try {
      await for (final entity in Directory.systemTemp.list(
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final name = entity.path.split(Platform.pathSeparator).last;
        final isCheckpointIdx =
            (name.startsWith('copilot_chk_') ||
                name.startsWith('copilot_diff_')) &&
            name.endsWith('.idx');
        if (!isCheckpointIdx) continue;
        try {
          final stat = await entity.stat();
          if (stat.modified.isBefore(cutoff)) {
            await entity.delete();
            removed++;
          }
        } catch (_) {}
      }
    } catch (_) {}
    return removed;
  }
}

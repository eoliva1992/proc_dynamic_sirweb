import 'dart:async';
import 'dart:io';

import '../models/operations_project_models.dart';
import 'copilot_config_service.dart';

/// Resultado del parseo de frontmatter YAML simple en archivos Markdown.
class ParsedMarkdownFrontmatter {
  final Map<String, String> fields;
  final List<String> tools;
  final String body;

  const ParsedMarkdownFrontmatter({
    required this.fields,
    required this.tools,
    required this.body,
  });
}

/// Escanea un proyecto de operaciones siguiendo la convención `.github/`
/// y `.agents/` de GitHub Copilot:
/// - `.github/copilot-instructions.md`
/// - `.github/instructions/*.instructions.md`
/// - `.github/agents/*.agent.md`
/// - `.github/skills/**/SKILL.md` (y `*.skill.md`)
/// - `.agents/skills/**/SKILL.md` (y `*.skill.md`)
class OperationsProjectService {
  OperationsProjectService._();

  static final OperationsProjectService instance = OperationsProjectService._();

  String? _watchedRootPath;
  final List<StreamSubscription<FileSystemEvent>> _watchSubscriptions =
      <StreamSubscription<FileSystemEvent>>[];
  Timer? _watchDebounceTimer;
  bool _reloadingFromWatch = false;
  bool _pendingWatchReload = false;

  /// Ruta actualmente monitoreada para recarga reactiva de `.md` en disco.
  String? get watchedRootPath => _watchedRootPath;

  /// Detiene cualquier monitoreo activo del sistema de archivos.
  Future<void> stopWatching() async {
    _watchDebounceTimer?.cancel();
    _watchDebounceTimer = null;
    _watchedRootPath = null;
    _pendingWatchReload = false;
    final subs = List<StreamSubscription<FileSystemEvent>>.from(
      _watchSubscriptions,
    );
    _watchSubscriptions.clear();
    for (final sub in subs) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
  }

  void _ensureWatching(String rootPath) {
    final normalized = rootPath.trim().replaceAll('/', Platform.pathSeparator);
    if (normalized.isEmpty) {
      unawaited(stopWatching());
      return;
    }
    if (_watchedRootPath != null &&
        _watchedRootPath!.toLowerCase() == normalized.toLowerCase() &&
        _watchSubscriptions.isNotEmpty) {
      return;
    }

    unawaited(_startWatching(normalized));
  }

  Future<void> _startWatching(String rootPath) async {
    await stopWatching();
    _watchedRootPath = rootPath;
    final sep = Platform.pathSeparator;
    final dirsToWatch = <Directory>[
      Directory('$rootPath$sep.github'),
      Directory('$rootPath$sep.agents${sep}skills'),
    ];

    for (final dir in dirsToWatch) {
      try {
        if (!await dir.exists()) continue;
        final sub = dir
            .watch(recursive: true)
            .listen(
              (event) => _onFileSystemEvent(rootPath, event),
              onError: (_) {},
              cancelOnError: false,
            );
        _watchSubscriptions.add(sub);
      } catch (_) {
        // Ignorar errores de watcher en sistemas de archivos no soportados.
      }
    }
  }

  void _onFileSystemEvent(String rootPath, FileSystemEvent event) {
    final lowerPath = event.path.toLowerCase();
    final isRelevant =
        lowerPath.endsWith('.md') ||
        event.type == FileSystemEvent.delete ||
        event.type == FileSystemEvent.move;
    if (!isRelevant) return;

    _watchDebounceTimer?.cancel();
    _watchDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      unawaited(_reloadFromWatch(rootPath));
    });
  }

  Future<void> _reloadFromWatch(String rootPath) async {
    if (_watchedRootPath == null ||
        _watchedRootPath!.toLowerCase() != rootPath.toLowerCase()) {
      return;
    }
    if (_reloadingFromWatch) {
      _pendingWatchReload = true;
      return;
    }
    _reloadingFromWatch = true;
    try {
      await loadProject(rootPath, updateSharedState: true, enableWatch: false);
    } catch (_) {
      // Silencioso: no interrumpir la sesión si un archivo está bloqueado.
    } finally {
      _reloadingFromWatch = false;
      if (_pendingWatchReload) {
        _pendingWatchReload = false;
        unawaited(_reloadFromWatch(rootPath));
      }
    }
  }

  /// Parsea un bloque de frontmatter YAML (`--- ... ---`) al inicio de [raw].
  /// Soporta campos escalares (`key: value`), listas en línea (`tools: [a, b]`)
  /// y listas multilínea con `- item`.
  static ParsedMarkdownFrontmatter parseMarkdownFrontmatter(String raw) {
    final normalized = raw.replaceAll('\r\n', '\n');
    if (!normalized.startsWith('---\n') && normalized != '---') {
      return ParsedMarkdownFrontmatter(
        fields: const <String, String>{},
        tools: const <String>[],
        body: normalized.trim(),
      );
    }

    final lines = normalized.split('\n');
    var endIndex = -1;
    for (var i = 1; i < lines.length; i++) {
      if (lines[i].trim() == '---') {
        endIndex = i;
        break;
      }
    }
    if (endIndex < 0) {
      return ParsedMarkdownFrontmatter(
        fields: const <String, String>{},
        tools: const <String>[],
        body: normalized.trim(),
      );
    }

    final fields = <String, String>{};
    final tools = <String>[];
    String? activeListKey;

    for (var i = 1; i < endIndex; i++) {
      final line = lines[i];
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;

      if (trimmed.startsWith('- ') && activeListKey == 'tools') {
        final item = _stripQuotes(trimmed.substring(2).trim());
        if (item.isNotEmpty) tools.add(item);
        continue;
      }

      final colonIdx = trimmed.indexOf(':');
      if (colonIdx <= 0) {
        activeListKey = null;
        continue;
      }

      final key = trimmed.substring(0, colonIdx).trim().toLowerCase();
      final value = trimmed.substring(colonIdx + 1).trim();

      if (key == 'tools') {
        if (value.isEmpty) {
          activeListKey = 'tools';
        } else {
          activeListKey = null;
          tools.addAll(_parseInlineList(value));
        }
        continue;
      }

      activeListKey = null;
      fields[key] = _stripQuotes(value);
    }

    final body = lines.sublist(endIndex + 1).join('\n').trim();
    return ParsedMarkdownFrontmatter(
      fields: Map<String, String>.unmodifiable(fields),
      tools: List<String>.unmodifiable(tools.toSet().toList()),
      body: body,
    );
  }

  static List<String> _parseInlineList(String raw) {
    var inner = raw.trim();
    if (inner.startsWith('[') && inner.endsWith(']')) {
      inner = inner.substring(1, inner.length - 1);
    }
    if (inner.trim().isEmpty) return const <String>[];
    return inner
        .split(',')
        .map((e) => _stripQuotes(e.trim()))
        .where((e) => e.isNotEmpty)
        .toList();
  }

  static String _stripQuotes(String s) {
    if (s.length >= 2) {
      if ((s.startsWith('"') && s.endsWith('"')) ||
          (s.startsWith("'") && s.endsWith("'"))) {
        return s.substring(1, s.length - 1).trim();
      }
    }
    return s;
  }

  static bool _looksLikeOrchestrator(String fileName, String displayName) {
    final hay = '${fileName.toLowerCase()} ${displayName.toLowerCase()}';
    return hay.contains('orchestrator') || hay.contains('orquestador');
  }

  static String _titleFromFileName(String fileName, String suffix) {
    var base = fileName;
    if (base.toLowerCase().endsWith(suffix.toLowerCase())) {
      base = base.substring(0, base.length - suffix.length);
    } else if (base.toLowerCase().endsWith('.md')) {
      base = base.substring(0, base.length - 3);
    }
    return base.replaceAll(RegExp(r'[-_]+'), ' ').trim();
  }

  static bool get _isFlutterTest =>
      Platform.environment.containsKey('FLUTTER_TEST');

  /// Carga y analiza los activos del proyecto de operaciones ubicado en [rootPath].
  ///
  /// Cuando [updateSharedState] es verdadero y [enableWatch] está activo
  /// (por defecto `true` en ejecución normal, `false` en `flutter test` salvo
  /// que se active explícitamente), inicia un watcher reactivo ligero (con
  /// debounce) sobre `.github/` y `.agents/skills/` para actualizar la
  /// configuración en memoria solo cuando cambien archivos en disco, sin costo
  /// de I/O en cada envío del chat.
  Future<OperationsProjectSnapshot> loadProject(
    String rootPath, {
    bool updateSharedState = true,
    bool? enableWatch,
  }) async {
    final shouldWatch = enableWatch ?? !_isFlutterTest;
    final trimmed = rootPath.trim();
    final now = DateTime.now();

    if (trimmed.isEmpty) {
      if (updateSharedState && shouldWatch) {
        await stopWatching();
      }
      final empty = OperationsProjectSnapshot(
        rootPath: '',
        exists: false,
        loadedAt: now,
      );
      if (updateSharedState) {
        CopilotConfigService.instance.setOperationsProject(empty);
      }
      return empty;
    }

    final rootDir = Directory(trimmed);
    if (!await rootDir.exists()) {
      if (updateSharedState && shouldWatch) {
        await stopWatching();
      }
      final missing = OperationsProjectSnapshot(
        rootPath: trimmed,
        exists: false,
        loadedAt: now,
        warnings: <String>[
          'La carpeta configurada no existe en este equipo: $trimmed',
        ],
      );
      if (updateSharedState) {
        CopilotConfigService.instance.setOperationsProject(missing);
      }
      return missing;
    }

    final warnings = <String>[];
    final instructions = <OperationsAsset>[];
    final agents = <OperationsAsset>[];
    final skills = <OperationsAsset>[];
    OperationsAsset? orchestrator;

    final sep = Platform.pathSeparator;
    final githubDir = Directory('${rootDir.path}$sep.github');
    final dotAgentsSkillsDir = Directory(
      '${rootDir.path}$sep.agents${sep}skills',
    );
    final hasGithubDir = await githubDir.exists();
    final hasDotAgentsSkillsDir = await dotAgentsSkillsDir.exists();

    if (!hasGithubDir && !hasDotAgentsSkillsDir) {
      warnings.add(
        'No se encontró la carpeta .github/ ni .agents/skills/ dentro del proyecto seleccionado.',
      );
    }

    if (hasGithubDir) {
      // 1) .github/copilot-instructions.md
      final rootInstructionsFile = File(
        '${githubDir.path}${sep}copilot-instructions.md',
      );
      if (await rootInstructionsFile.exists()) {
        try {
          final raw = await rootInstructionsFile.readAsString();
          final stat = await rootInstructionsFile.lastModified();
          final parsed = parseMarkdownFrontmatter(raw);
          instructions.add(
            OperationsAsset(
              id: 'instruction:copilot-instructions',
              name: parsed.fields['name'] ?? 'copilot-instructions.md',
              description:
                  parsed.fields['description'] ??
                  'Instrucciones globales del proyecto de operaciones.',
              relativePath: '.github/copilot-instructions.md',
              fullPath: rootInstructionsFile.path,
              kind: OperationsAssetKind.instruction,
              applyTo: parsed.fields['applyto'] ?? '**',
              content: parsed.body,
              lastModified: stat,
            ),
          );
        } catch (e) {
          warnings.add('No se pudo leer .github/copilot-instructions.md: $e');
        }
      }

      // 2) .github/instructions/*.instructions.md
      final instructionsDir = Directory('${githubDir.path}${sep}instructions');
      if (await instructionsDir.exists()) {
        final files = await _listMarkdownFiles(
          instructionsDir,
          suffix: '.instructions.md',
        );
        for (final file in files) {
          final fileName = _fileName(file.path);
          try {
            final raw = await file.readAsString();
            final stat = await file.lastModified();
            final parsed = parseMarkdownFrontmatter(raw);
            final name = parsed.fields['name']?.isNotEmpty == true
                ? parsed.fields['name']!
                : _titleFromFileName(fileName, '.instructions.md');
            instructions.add(
              OperationsAsset(
                id: 'instruction:$fileName',
                name: name,
                description: parsed.fields['description'] ?? '',
                relativePath: '.github/instructions/$fileName',
                fullPath: file.path,
                kind: OperationsAssetKind.instruction,
                applyTo: parsed.fields['applyto'],
                content: parsed.body,
                lastModified: stat,
              ),
            );
          } catch (e) {
            warnings.add('Error leyendo instrucción $fileName: $e');
          }
        }
      }

      // 3) .github/agents/*.agent.md (o *.md en .github/agents/)
      final agentsDir = Directory('${githubDir.path}${sep}agents');
      if (await agentsDir.exists()) {
        final files = await _listMarkdownFiles(agentsDir, suffix: '.agent.md');
        final fallbackMd = files.isEmpty
            ? await _listMarkdownFiles(agentsDir, suffix: '.md')
            : files;
        for (final file in fallbackMd) {
          final fileName = _fileName(file.path);
          try {
            final raw = await file.readAsString();
            final stat = await file.lastModified();
            final parsed = parseMarkdownFrontmatter(raw);
            final name = parsed.fields['name']?.isNotEmpty == true
                ? parsed.fields['name']!
                : _titleFromFileName(fileName, '.agent.md');
            final isOrch =
                orchestrator == null && _looksLikeOrchestrator(fileName, name);
            final asset = OperationsAsset(
              id: 'agent:$fileName',
              name: name,
              description: parsed.fields['description'] ?? '',
              relativePath: '.github/agents/$fileName',
              fullPath: file.path,
              kind: isOrch
                  ? OperationsAssetKind.orchestrator
                  : OperationsAssetKind.agent,
              content: parsed.body,
              declaredTools: parsed.tools,
              lastModified: stat,
            );
            if (isOrch) {
              orchestrator = asset;
            } else {
              agents.add(asset);
            }
          } catch (e) {
            warnings.add('Error leyendo agente $fileName: $e');
          }
        }
      }
    }

    // 4) Skills: .github/skills/ y .agents/skills/
    final seenSkillPaths = <String>{};
    await _scanSkillsDirectory(
      skillsDir: Directory('${githubDir.path}${sep}skills'),
      relativePrefix: '.github/skills',
      seenNormalizedPaths: seenSkillPaths,
      out: skills,
      warnings: warnings,
    );
    await _scanSkillsDirectory(
      skillsDir: dotAgentsSkillsDir,
      relativePrefix: '.agents/skills',
      seenNormalizedPaths: seenSkillPaths,
      out: skills,
      warnings: warnings,
    );

    if ((hasGithubDir || hasDotAgentsSkillsDir) &&
        orchestrator == null &&
        agents.isEmpty &&
        instructions.isEmpty &&
        skills.isEmpty) {
      warnings.add(
        'La carpeta del proyecto no contiene copilot-instructions.md, agents/*.agent.md, instructions/*.instructions.md ni skills.',
      );
    }

    final snapshot = OperationsProjectSnapshot(
      rootPath: trimmed,
      exists: true,
      orchestrator: orchestrator,
      agents: List<OperationsAsset>.unmodifiable(agents),
      instructions: List<OperationsAsset>.unmodifiable(instructions),
      skills: List<OperationsAsset>.unmodifiable(skills),
      loadedAt: now,
      warnings: List<String>.unmodifiable(warnings),
    );
    if (updateSharedState) {
      CopilotConfigService.instance.setOperationsProject(snapshot);
      if (shouldWatch) {
        _ensureWatching(trimmed);
      }
    }
    return snapshot;
  }

  /// Calcula de forma liviana (solo `stat` / `lastModified`, sin leer el
  /// contenido de los archivos) la firma de activos de IA en [rootPath].
  ///
  /// El formato coincide exactamente con [OperationsProjectSnapshot.assetsSignature],
  /// permitiendo detectar ediciones, altas o bajas de skills, agentes o
  /// instrucciones en disco en pocos milisegundos.
  Future<String> computeAssetsSignature(String rootPath) async {
    final trimmed = rootPath.trim();
    if (trimmed.isEmpty) return 'missing';
    final rootDir = Directory(trimmed);
    if (!await rootDir.exists()) return 'missing';

    final sep = Platform.pathSeparator;
    final githubDir = Directory('${rootDir.path}$sep.github');
    final dotAgentsSkillsDir = Directory(
      '${rootDir.path}$sep.agents${sep}skills',
    );
    final entries = <String>[];

    if (await githubDir.exists()) {
      final copilotInstrFile = File(
        '${githubDir.path}${sep}copilot-instructions.md',
      );
      if (await copilotInstrFile.exists()) {
        final stat = await copilotInstrFile.lastModified();
        entries.add(
          '.github/copilot-instructions.md:${stat.millisecondsSinceEpoch}',
        );
      }

      final instrDir = Directory('${githubDir.path}${sep}instructions');
      if (await instrDir.exists()) {
        final files = await _listMarkdownFiles(
          instrDir,
          suffix: '.instructions.md',
        );
        for (final f in files) {
          final fileName = _fileName(f.path);
          final stat = await f.lastModified();
          entries.add(
            '.github/instructions/${fileName.toLowerCase()}:${stat.millisecondsSinceEpoch}',
          );
        }
      }

      final agentsDir = Directory('${githubDir.path}${sep}agents');
      if (await agentsDir.exists()) {
        final files = await _listMarkdownFiles(agentsDir, suffix: '.agent.md');
        for (final f in files) {
          final fileName = _fileName(f.path);
          final stat = await f.lastModified();
          entries.add(
            '.github/agents/${fileName.toLowerCase()}:${stat.millisecondsSinceEpoch}',
          );
        }
      }
    }

    final seenSkillPaths = <String>{};
    await _collectSkillSignatureEntries(
      skillsDir: Directory('${githubDir.path}${sep}skills'),
      relativePrefix: '.github/skills',
      seenNormalizedPaths: seenSkillPaths,
      out: entries,
    );
    await _collectSkillSignatureEntries(
      skillsDir: dotAgentsSkillsDir,
      relativePrefix: '.agents/skills',
      seenNormalizedPaths: seenSkillPaths,
      out: entries,
    );

    entries.sort();
    return entries.join('|');
  }

  static Future<void> _collectSkillSignatureEntries({
    required Directory skillsDir,
    required String relativePrefix,
    required Set<String> seenNormalizedPaths,
    required List<String> out,
  }) async {
    if (!await skillsDir.exists()) return;
    final rootPrefix = skillsDir.path.replaceAll('\\', '/');
    await for (final entity in skillsDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final normalized = entity.path.replaceAll('\\', '/');
      final lower = normalized.toLowerCase();
      final nameLower = _fileName(normalized).toLowerCase();
      final relInside = normalized.length > rootPrefix.length
          ? normalized
                .substring(rootPrefix.length)
                .replaceFirst(RegExp(r'^/+'), '')
          : _fileName(normalized);
      final isDirectChild = !relInside.contains('/');
      final isSkillFile =
          nameLower == 'skill.md' ||
          lower.endsWith('.skill.md') ||
          (isDirectChild && lower.endsWith('.md'));
      if (!isSkillFile) continue;

      final dedupKey = lower;
      if (!seenNormalizedPaths.add(dedupKey)) continue;
      final relPath = '$relativePrefix/$relInside'.toLowerCase();
      try {
        final stat = await entity.lastModified();
        out.add('$relPath:${stat.millisecondsSinceEpoch}');
      } catch (_) {}
    }
  }

  static Future<void> _scanSkillsDirectory({
    required Directory skillsDir,
    required String relativePrefix,
    required Set<String> seenNormalizedPaths,
    required List<OperationsAsset> out,
    required List<String> warnings,
  }) async {
    if (!await skillsDir.exists()) return;

    final skillFiles = <File>[];
    final rootPrefix = skillsDir.path.replaceAll('\\', '/');

    await for (final entity in skillsDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final normalized = entity.path.replaceAll('\\', '/');
      final lower = normalized.toLowerCase();
      final nameLower = _fileName(normalized).toLowerCase();
      final relInside = normalized.length > rootPrefix.length
          ? normalized
                .substring(rootPrefix.length)
                .replaceFirst(RegExp(r'^/+'), '')
          : _fileName(normalized);
      final isDirectChild = !relInside.contains('/');

      final isSkillFile =
          nameLower == 'skill.md' ||
          lower.endsWith('.skill.md') ||
          (isDirectChild && lower.endsWith('.md'));
      if (isSkillFile) {
        skillFiles.add(entity);
      }
    }

    skillFiles.sort(
      (a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()),
    );

    for (final file in skillFiles) {
      final normalized = file.path.replaceAll('\\', '/');
      final dedupKey = normalized.toLowerCase();
      if (!seenNormalizedPaths.add(dedupKey)) continue;

      final relInside = normalized.length > rootPrefix.length
          ? normalized
                .substring(rootPrefix.length)
                .replaceFirst(RegExp(r'^/+'), '')
          : _fileName(normalized);
      final relPath = '$relativePrefix/$relInside';
      final fileName = _fileName(normalized);

      try {
        final raw = await file.readAsString();
        final stat = await file.lastModified();
        final parsed = parseMarkdownFrontmatter(raw);
        final fallbackName = fileName.toLowerCase() == 'skill.md'
            ? _parentFolderName(relInside)
            : _titleFromFileName(fileName, '.skill.md');
        final displayName = parsed.fields['name']?.isNotEmpty == true
            ? parsed.fields['name']!
            : (fallbackName.isNotEmpty ? fallbackName : fileName);

        out.add(
          OperationsAsset(
            id: 'skill:$relPath',
            name: displayName,
            description: parsed.fields['description'] ?? '',
            relativePath: relPath,
            fullPath: file.path,
            kind: OperationsAssetKind.skill,
            content: parsed.body,
            declaredTools: parsed.tools,
            lastModified: stat,
          ),
        );
      } catch (e) {
        warnings.add('Error leyendo skill $relPath: $e');
      }
    }
  }

  static String _parentFolderName(String relInside) {
    final segments = relInside
        .split('/')
        .where((s) => s.trim().isNotEmpty)
        .toList();
    if (segments.length >= 2) {
      return segments[segments.length - 2]
          .replaceAll(RegExp(r'[-_]+'), ' ')
          .trim();
    }
    return '';
  }

  static Future<List<File>> _listMarkdownFiles(
    Directory dir, {
    required String suffix,
  }) async {
    final lowerSuffix = suffix.toLowerCase();
    final out = <File>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith(lowerSuffix)) {
        out.add(entity);
      }
    }
    out.sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    return out;
  }

  static String _fileName(String path) {
    final normalized = path.replaceAll('\\', '/');
    final idx = normalized.lastIndexOf('/');
    return idx >= 0 ? normalized.substring(idx + 1) : normalized;
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Caso resuelto y persistido por el equipo como memoria de aprendizaje de IA.
/// Se almacena en `<operationsProjectPath>/.copilot-memory/cases/wi-<id>.md`
/// con frontmatter YAML + cuerpo Markdown (y un índice compacto `index.json`).
class CopilotLearnedCase {
  final int workItemId;
  final String title;
  final String workItemType;
  final String? areaPath;
  final List<String> tags;
  final List<String> keywords;
  final List<String> objects;
  final String summary;
  final DateTime savedAt;
  final String? savedBy;
  final String? relativePath;

  const CopilotLearnedCase({
    required this.workItemId,
    required this.title,
    this.workItemType = 'Work Item',
    this.areaPath,
    this.tags = const <String>[],
    this.keywords = const <String>[],
    this.objects = const <String>[],
    required this.summary,
    required this.savedAt,
    this.savedBy,
    this.relativePath,
  });

  Map<String, dynamic> toIndexJson() => <String, dynamic>{
    'workItemId': workItemId,
    'title': title,
    'workItemType': workItemType,
    if (areaPath != null && areaPath!.isNotEmpty) 'areaPath': areaPath,
    'tags': tags,
    'keywords': keywords,
    if (objects.isNotEmpty) 'objects': objects,
    'summary': summary,
    'savedAt': savedAt.toIso8601String(),
    if (savedBy != null && savedBy!.isNotEmpty) 'savedBy': savedBy,
    if (relativePath != null && relativePath!.isNotEmpty)
      'relativePath': relativePath,
  };

  factory CopilotLearnedCase.fromIndexJson(Map<String, dynamic> json) {
    final rawId = json['workItemId'];
    final id = rawId is int ? rawId : int.tryParse('$rawId') ?? 0;
    final rawTags = json['tags'];
    final rawKeywords = json['keywords'];
    final rawObjects = json['objects'];
    return CopilotLearnedCase(
      workItemId: id,
      title: json['title']?.toString() ?? 'Work Item #$id',
      workItemType: json['workItemType']?.toString() ?? 'Work Item',
      areaPath: json['areaPath']?.toString(),
      tags: rawTags is List
          ? rawTags
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList()
          : const <String>[],
      keywords: rawKeywords is List
          ? rawKeywords
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList()
          : const <String>[],
      objects: rawObjects is List
          ? rawObjects
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList()
          : const <String>[],
      summary: json['summary']?.toString() ?? '',
      savedAt:
          DateTime.tryParse(json['savedAt']?.toString() ?? '') ??
          DateTime.now(),
      savedBy: json['savedBy']?.toString(),
      relativePath: json['relativePath']?.toString(),
    );
  }

  /// Serializa el caso como archivo Markdown con frontmatter YAML para que
  /// sea legible por humanos, compartible por Git e indexable por Graphify.
  String toMarkdown() {
    final buf = StringBuffer();
    buf.writeln('---');
    buf.writeln('work_item_id: $workItemId');
    buf.writeln('title: ${_escapeYaml(title)}');
    buf.writeln('type: ${_escapeYaml(workItemType)}');
    if (areaPath != null && areaPath!.trim().isNotEmpty) {
      buf.writeln('area: ${_escapeYaml(areaPath!.trim())}');
    }
    if (tags.isNotEmpty) {
      buf.writeln('tags: [${tags.map(_escapeYaml).join(', ')}]');
    }
    if (keywords.isNotEmpty) {
      buf.writeln('keywords: [${keywords.map(_escapeYaml).join(', ')}]');
    }
    if (objects.isNotEmpty) {
      buf.writeln('objects: [${objects.map(_escapeYaml).join(', ')}]');
    }
    buf.writeln('saved_at: ${savedAt.toIso8601String()}');
    if (savedBy != null && savedBy!.trim().isNotEmpty) {
      buf.writeln('saved_by: ${_escapeYaml(savedBy!.trim())}');
    }
    buf.writeln('---');
    buf.writeln();
    buf.writeln('# Caso WI #$workItemId — $title');
    buf.writeln();
    buf.writeln(summary.trim());
    return buf.toString();
  }

  static String _escapeYaml(String value) {
    final cleaned = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.contains(':') ||
        cleaned.contains('#') ||
        cleaned.contains('[') ||
        cleaned.contains(']') ||
        cleaned.contains(',') ||
        cleaned.contains('"')) {
      return '"${cleaned.replaceAll('"', '\\"')}"';
    }
    return cleaned;
  }
}

/// Resultado de recuperación de memoria previa + mapa de Graphify para un WI.
class CopilotMemoryRetrieval {
  /// Caso previo guardado específicamente para el mismo Work Item, si existe.
  final CopilotLearnedCase? exactCase;
  final List<CopilotLearnedCase> similarCases;
  final List<String> graphHints;
  final List<String> objectHints;
  final List<String> localFileHints;

  const CopilotMemoryRetrieval({
    this.exactCase,
    this.similarCases = const <CopilotLearnedCase>[],
    this.graphHints = const <String>[],
    this.objectHints = const <String>[],
    this.localFileHints = const <String>[],
  });

  bool get isEmpty =>
      exactCase == null &&
      similarCases.isEmpty &&
      graphHints.isEmpty &&
      objectHints.isEmpty &&
      localFileHints.isEmpty;

  /// Formatea un bloque Markdown compacto para inyectar en el prompt.
  String toPromptSection({int maxChars = 3000}) {
    if (isEmpty) return '';
    final buf = StringBuffer();
    buf.writeln('## Memoria de casos resueltos y mapa del proyecto');
    buf.writeln(
      'IMPORTANTE (eficiencia): ya existe aprendizaje verificado del equipo y/o '
      'rutas locales pre-localizadas. Ve DIRECTO a los objetos, procedimientos, '
      'reglas y archivos mencionados abajo; evita repetir búsquedas exploratorias '
      'amplias en MCP/Oracle/Azure DevOps y valida únicamente lo necesario.',
    );

    if (exactCase != null) {
      final c = exactCase!;
      final snippet = c.summary.length > 1200
          ? '${c.summary.substring(0, 1200)}…'
          : c.summary;
      buf.writeln();
      buf.writeln('### Análisis previo verificado para este mismo Work Item');
      buf.writeln('- **WI #${c.workItemId} (${c.title})**');
      if (c.tags.isNotEmpty) {
        buf.writeln('  - Tags: ${c.tags.join(', ')}');
      }
      if (c.objects.isNotEmpty) {
        buf.writeln('  - Objetos/reglas: ${c.objects.join(', ')}');
      }
      buf.writeln('  - Hallazgo guardado: ${snippet.replaceAll('\n', ' ')}');
    }

    if (objectHints.isNotEmpty) {
      buf.writeln();
      buf.writeln('### Memoria por objeto Oracle / regla de negocio');
      for (final o in objectHints) {
        buf.writeln('- $o');
      }
    }

    if (similarCases.isNotEmpty) {
      buf.writeln();
      buf.writeln('### Casos similares resueltos previamente');
      for (final c in similarCases) {
        final snippet = c.summary.length > 520
            ? '${c.summary.substring(0, 520)}…'
            : c.summary;
        buf.writeln('- **WI #${c.workItemId} (${c.title})**');
        if (c.tags.isNotEmpty) {
          buf.writeln('  - Tags: ${c.tags.join(', ')}');
        }
        buf.writeln('  - Aprendizaje: ${snippet.replaceAll('\n', ' ')}');
      }
    }

    if (localFileHints.isNotEmpty) {
      buf.writeln();
      buf.writeln(
        '### Archivos locales detectados en el proyecto de operaciones',
      );
      for (final f in localFileHints) {
        buf.writeln('- $f');
      }
    }

    if (graphHints.isNotEmpty) {
      buf.writeln();
      buf.writeln('### Nodos/módulos relevantes en Graphify');
      for (final h in graphHints) {
        buf.writeln('- $h');
      }
    }

    final text = buf.toString().trim();
    if (text.length <= maxChars) return text;
    return '${text.substring(0, maxChars)}…';
  }

  /// Versión compacta en una sola línea pensada para inyectarse dentro de
  /// comandos slash (`/find -az:wi <id>`) sin superar el límite de `-p`.
  String toCompactSlashHint({int maxChars = 1500}) {
    if (isEmpty) return '';
    final parts = <String>[
      'Memoria previa verificada (usa estos objetos/rutas para ir directo y evitar pasos exploratorios redundantes):',
    ];
    if (exactCase != null) {
      final c = exactCase!;
      final clean = c.summary.replaceAll(RegExp(r'\s+'), ' ').trim();
      final snippet = clean.length > 760
          ? '${clean.substring(0, 760)}…'
          : clean;
      parts.add('Mismo WI #${c.workItemId}: $snippet');
    }
    if (objectHints.isNotEmpty) {
      parts.add('Objetos conocidos: ${objectHints.take(3).join(' | ')}');
    }
    if (localFileHints.isNotEmpty) {
      parts.add('Archivos locales: ${localFileHints.take(4).join(', ')}');
    }
    if (similarCases.isNotEmpty) {
      final sims = similarCases
          .take(2)
          .map((c) {
            final clean = c.summary.replaceAll(RegExp(r'\s+'), ' ').trim();
            final snippet = clean.length > 200
                ? '${clean.substring(0, 200)}…'
                : clean;
            return 'WI #${c.workItemId} (${c.title}): $snippet';
          })
          .join(' | ');
      parts.add('Casos similares: $sims');
    }
    if (graphHints.isNotEmpty) {
      parts.add('Graphify: ${graphHints.take(3).join('; ')}');
    }
    final joined = parts.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (joined.length <= maxChars) return joined;
    return '${joined.substring(0, maxChars)}…';
  }
}

/// Resultado de sincronizar `.copilot-memory/` con Git en el proyecto de operaciones.
class CopilotMemoryGitSyncResult {
  final bool attempted;
  final bool committed;
  final bool pushed;
  final String? branch;
  final String message;
  final bool isError;

  const CopilotMemoryGitSyncResult({
    required this.attempted,
    required this.committed,
    required this.pushed,
    this.branch,
    required this.message,
    this.isError = false,
  });
}

/// Firma inyectable para ejecutar comandos `git` en pruebas unitarias.
typedef CopilotMemoryGitRunner =
    Future<ProcessResult> Function(
      List<String> args, {
      required String workingDirectory,
      Map<String, String>? environment,
    });

/// Gestiona la base de aprendizaje local/compartida (`.copilot-memory/`)
/// dentro del proyecto de operaciones (o en una carpeta local de respaldo)
/// y consulta `graphify-out/GRAPH_REPORT.md` cuando existe para acelerar el
/// análisis de nuevos Work Items.
class CopilotMemoryService {
  CopilotMemoryService._();

  static final CopilotMemoryService instance = CopilotMemoryService._();

  static const String memoryFolderName = '.copilot-memory';
  static const String casesFolderName = 'cases';
  static const String objectsFolderName = 'objects';
  static const String indexFileName = 'index.json';
  static const int _maxSummaryChars = 2400;
  static const Duration _pullCooldown = Duration(minutes: 5);
  final Map<String, DateTime> _lastPullByRepo = <String, DateTime>{};

  static const Set<String> _stopWords = <String>{
    'para',
    'como',
    'pero',
    'cuando',
    'donde',
    'desde',
    'hasta',
    'sobre',
    'entre',
    'hacia',
    'este',
    'esta',
    'estos',
    'estas',
    'unos',
    'unas',
    'tiene',
    'tener',
    'puede',
    'debe',
    'hacer',
    'solo',
    'todo',
    'toda',
    'todos',
    'todas',
    'error',
    'fallo',
    'issue',
    'ticket',
    'work',
    'item',
    'azure',
    'devops',
    'with',
    'from',
    'that',
    'this',
    'have',
    'will',
    'should',
    'would',
    'could',
    'into',
    'also',
    'more',
    'than',
  };

  /// Resuelve la carpeta raíz de memoria. Si [operationsProjectPath] existe,
  /// se guarda dentro de `<operationsProjectPath>/.copilot-memory` para que
  /// pueda compartirse por Git e indexarse con Graphify. En caso contrario usa
  /// un respaldo local del usuario (`%LOCALAPPDATA%/proc_dynamic_sirweb/.copilot-memory`).
  Directory resolveMemoryDirectory({String? operationsProjectPath}) {
    final trimmed = operationsProjectPath?.trim() ?? '';
    if (trimmed.isNotEmpty) {
      final projectDir = Directory(trimmed);
      if (projectDir.existsSync()) {
        return Directory(
          '${projectDir.path}${Platform.pathSeparator}$memoryFolderName',
        );
      }
    }
    final localAppData =
        Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    return Directory(
      '$localAppData${Platform.pathSeparator}proc_dynamic_sirweb'
      '${Platform.pathSeparator}$memoryFolderName',
    );
  }

  /// Guarda (o actualiza) un caso resuelto en Markdown y actualiza `index.json`
  /// y fichas por objeto Oracle/regla detectados (`objects/<OBJETO>.md`).
  Future<CopilotLearnedCase> saveCase({
    required int workItemId,
    required String title,
    String workItemType = 'Work Item',
    String? areaPath,
    List<String> tags = const <String>[],
    required String summary,
    String? savedBy,
    String? operationsProjectPath,
  }) async {
    final cleanedSummary = _compactSummary(summary);
    final combinedText =
        '$title ${areaPath ?? ''} ${tags.join(' ')} $cleanedSummary';
    final keywords = extractKeywords(combinedText);
    final detectedObjects = extractOracleObjects(combinedText);

    final memDir = resolveMemoryDirectory(
      operationsProjectPath: operationsProjectPath,
    );
    final casesDir = Directory(
      '${memDir.path}${Platform.pathSeparator}$casesFolderName',
    );
    if (!casesDir.existsSync()) {
      casesDir.createSync(recursive: true);
    }

    final fileName = 'wi-$workItemId.md';
    final relPath = '$memoryFolderName/$casesFolderName/$fileName';
    final learned = CopilotLearnedCase(
      workItemId: workItemId,
      title: title.trim().isEmpty ? 'Work Item #$workItemId' : title.trim(),
      workItemType: workItemType.trim().isEmpty
          ? 'Work Item'
          : workItemType.trim(),
      areaPath: areaPath?.trim(),
      tags: tags.map((t) => t.trim()).where((t) => t.isNotEmpty).toList(),
      keywords: keywords,
      objects: detectedObjects,
      summary: cleanedSummary,
      savedAt: DateTime.now(),
      savedBy: savedBy?.trim(),
      relativePath: relPath,
    );

    final caseFile = File('${casesDir.path}${Platform.pathSeparator}$fileName');
    await caseFile.writeAsString(learned.toMarkdown(), flush: true);

    if (detectedObjects.isNotEmpty) {
      await _updateObjectNotes(
        memDir: memDir,
        learned: learned,
        objects: detectedObjects,
      );
    }

    final existing = await loadCases(
      operationsProjectPath: operationsProjectPath,
    );
    final updated = <CopilotLearnedCase>[
      learned,
      ...existing.where((c) => c.workItemId != workItemId),
    ];

    final indexFile = File(
      '${memDir.path}${Platform.pathSeparator}$indexFileName',
    );
    await indexFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
        'version': 1,
        'updatedAt': DateTime.now().toIso8601String(),
        'cases': updated.map((c) => c.toIndexJson()).toList(),
      }),
      flush: true,
    );

    return learned;
  }

  Future<void> _updateObjectNotes({
    required Directory memDir,
    required CopilotLearnedCase learned,
    required List<String> objects,
  }) async {
    final objectsDir = Directory(
      '${memDir.path}${Platform.pathSeparator}$objectsFolderName',
    );
    if (!objectsDir.existsSync()) {
      objectsDir.createSync(recursive: true);
    }
    final shortSummary = learned.summary.replaceAll(RegExp(r'\s+'), ' ').trim();
    final clipped = shortSummary.length > 420
        ? '${shortSummary.substring(0, 420)}…'
        : shortSummary;
    final entryHeader = '## WI #${learned.workItemId} — ${learned.title}';
    final entryBlock =
        '$entryHeader\n- Fecha: ${learned.savedAt.toIso8601String()}\n- Hallazgo: $clipped\n';

    for (final obj in objects.take(8)) {
      final safeName = obj.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
      if (safeName.isEmpty) continue;
      final file = File(
        '${objectsDir.path}${Platform.pathSeparator}$safeName.md',
      );
      if (file.existsSync()) {
        final current = await file.readAsString();
        if (current.contains('## WI #${learned.workItemId} ')) {
          continue;
        }
        await file.writeAsString(
          '${current.trimRight()}\n\n$entryBlock',
          flush: true,
        );
      } else {
        await file.writeAsString(
          '# Objeto / Regla: $obj\n\n$entryBlock',
          flush: true,
        );
      }
    }
  }

  /// Carga todos los casos almacenados en `index.json`.
  Future<List<CopilotLearnedCase>> loadCases({
    String? operationsProjectPath,
  }) async {
    final memDir = resolveMemoryDirectory(
      operationsProjectPath: operationsProjectPath,
    );
    final indexFile = File(
      '${memDir.path}${Platform.pathSeparator}$indexFileName',
    );
    if (!indexFile.existsSync()) return const <CopilotLearnedCase>[];

    try {
      final raw = await indexFile.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const <CopilotLearnedCase>[];
      final rawCases = decoded['cases'];
      if (rawCases is! List) return const <CopilotLearnedCase>[];
      final cases = <CopilotLearnedCase>[];
      for (final item in rawCases) {
        if (item is Map) {
          cases.add(
            CopilotLearnedCase.fromIndexJson(Map<String, dynamic>.from(item)),
          );
        }
      }
      return cases;
    } catch (_) {
      return const <CopilotLearnedCase>[];
    }
  }

  /// Recupera el caso previo del mismo Work Item (si [includeCurrentWorkItem]
  /// es `true`), los [maxCases] casos más similares y, si existe
  /// `graphify-out/GRAPH_REPORT.md`, pistas de módulos/hubs relacionados en
  /// milisegundos sin cargar grafos gigantes en RAM.
  Future<CopilotMemoryRetrieval> retrieveRelevantContext({
    required int currentWorkItemId,
    required String queryText,
    String? areaPath,
    List<String> tags = const <String>[],
    String? operationsProjectPath,
    int maxCases = 3,
    int maxGraphHints = 5,
    bool includeCurrentWorkItem = true,
  }) async {
    final cases = await loadCases(operationsProjectPath: operationsProjectPath);
    CopilotLearnedCase? exactCase;
    if (includeCurrentWorkItem) {
      for (final c in cases) {
        if (c.workItemId == currentWorkItemId) {
          exactCase = c;
          break;
        }
      }
    }

    final queryTokens = extractKeywords(
      '$queryText ${areaPath ?? ''} ${tags.join(' ')}',
    ).toSet();
    final queryObjects = extractOracleObjects(
      '$queryText ${areaPath ?? ''} ${tags.join(' ')}',
    );
    if (queryTokens.isEmpty && queryObjects.isEmpty && exactCase == null) {
      return const CopilotMemoryRetrieval();
    }

    final scored = <({CopilotLearnedCase item, int score})>[];
    final areaLower = areaPath?.trim().toLowerCase();
    final tagSet = tags.map((t) => t.trim().toLowerCase()).toSet();
    final queryObjSet = queryObjects.map((o) => o.toUpperCase()).toSet();

    if (queryTokens.isNotEmpty || queryObjSet.isNotEmpty) {
      for (final c in cases) {
        if (c.workItemId == currentWorkItemId) continue;
        var score = 0;
        for (final kw in c.keywords) {
          if (queryTokens.contains(kw)) score += 3;
        }
        for (final obj in c.objects) {
          if (queryObjSet.contains(obj.toUpperCase())) score += 8;
        }
        final titleTokens = extractKeywords(c.title).toSet();
        for (final tk in titleTokens) {
          if (queryTokens.contains(tk)) score += 4;
        }
        if (areaLower != null &&
            areaLower.isNotEmpty &&
            c.areaPath?.trim().toLowerCase() == areaLower) {
          score += 5;
        }
        for (final t in c.tags) {
          if (tagSet.contains(t.toLowerCase())) score += 4;
        }
        if (score >= 4) {
          scored.add((item: c, score: score));
        }
      }
    }

    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      return b.item.savedAt.compareTo(a.item.savedAt);
    });

    final topCases = scored.take(maxCases).map((e) => e.item).toList();
    final objectHints = await _queryObjectMemoryHints(
      operationsProjectPath: operationsProjectPath,
      queryObjects: queryObjects,
      queryTokens: queryTokens,
      maxHints: 3,
    );
    final localFileHints = await _findLocalObjectFiles(
      operationsProjectPath: operationsProjectPath,
      queryObjects: queryObjects,
      maxFiles: 5,
    );
    final graphHints = queryTokens.isEmpty
        ? const <String>[]
        : await _queryGraphifyReportHints(
            operationsProjectPath: operationsProjectPath,
            queryTokens: queryTokens,
            maxHints: maxGraphHints,
          );

    return CopilotMemoryRetrieval(
      exactCase: exactCase,
      similarCases: topCases,
      graphHints: graphHints,
      objectHints: objectHints,
      localFileHints: localFileHints,
    );
  }

  /// Sincroniza en segundo plano las memorias compartidas por el equipo
  /// ejecutando `git pull --ff-only` (con enfriamiento de 5 min por repo).
  /// Nunca lanza excepción ni modifica cambios locales sin commitear.
  Future<bool> pullMemoryFromGit({
    required String operationsProjectPath,
    bool force = false,
    @visibleForTesting CopilotMemoryGitRunner? gitRunner,
  }) async {
    final repoPath = operationsProjectPath.trim();
    if (repoPath.isEmpty || !Directory(repoPath).existsSync()) return false;

    final now = DateTime.now();
    if (!force) {
      final last = _lastPullByRepo[repoPath];
      if (last != null && now.difference(last) < _pullCooldown) {
        return false;
      }
    }
    _lastPullByRepo[repoPath] = now;

    final runner = gitRunner ?? _defaultGitRunner;
    final env = <String, String>{'GIT_TERMINAL_PROMPT': '0'};
    try {
      final inside = await runner(
        const <String>['rev-parse', '--is-inside-work-tree'],
        workingDirectory: repoPath,
        environment: env,
      );
      if (inside.exitCode != 0 ||
          inside.stdout.toString().trim().toLowerCase() != 'true') {
        return false;
      }
      final pull = await runner(
        const <String>['pull', '--ff-only', '--quiet'],
        workingDirectory: repoPath,
        environment: env,
      );
      return pull.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Sincroniza únicamente los archivos generados en `.copilot-memory/` con el
  /// repositorio Git de [operationsProjectPath] ejecutando:
  /// `git add -- <files>`, `git commit -m ... -- <files>` y `git push`.
  ///
  /// El alcance `-- <files>` garantiza que nunca se incluyan otros cambios que
  /// el usuario tenga modificados o en staging en el repositorio.
  Future<CopilotMemoryGitSyncResult> syncMemoryToGit({
    required String operationsProjectPath,
    required int workItemId,
    String? title,
    List<String>? relativeFiles,
    @visibleForTesting CopilotMemoryGitRunner? gitRunner,
  }) async {
    final repoPath = operationsProjectPath.trim();
    if (repoPath.isEmpty || !Directory(repoPath).existsSync()) {
      return const CopilotMemoryGitSyncResult(
        attempted: false,
        committed: false,
        pushed: false,
        message:
            'Sin proyecto de operaciones configurado para sincronizar Git.',
      );
    }

    final runner = gitRunner ?? _defaultGitRunner;
    final env = <String, String>{'GIT_TERMINAL_PROMPT': '0'};

    try {
      final insideCheck = await runner(
        const <String>['rev-parse', '--is-inside-work-tree'],
        workingDirectory: repoPath,
        environment: env,
      );
      if (insideCheck.exitCode != 0 ||
          insideCheck.stdout.toString().trim().toLowerCase() != 'true') {
        return const CopilotMemoryGitSyncResult(
          attempted: false,
          committed: false,
          pushed: false,
          message: 'La carpeta del proyecto de operaciones no es un repo Git.',
        );
      }

      final branchRes = await runner(
        const <String>['rev-parse', '--abbrev-ref', 'HEAD'],
        workingDirectory: repoPath,
        environment: env,
      );
      final branch = branchRes.exitCode == 0
          ? branchRes.stdout.toString().trim()
          : null;

      final objectsDir = Directory(
        '$repoPath${Platform.pathSeparator}$memoryFolderName'
        '${Platform.pathSeparator}$objectsFolderName',
      );
      final files = (relativeFiles != null && relativeFiles.isNotEmpty)
          ? relativeFiles
          : <String>[
              '$memoryFolderName/$casesFolderName/wi-$workItemId.md',
              '$memoryFolderName/$indexFileName',
              if (objectsDir.existsSync())
                '$memoryFolderName/$objectsFolderName',
            ];

      final addRes = await runner(
        <String>['add', '--', ...files],
        workingDirectory: repoPath,
        environment: env,
      );
      if (addRes.exitCode != 0) {
        final err = _gitErrorSummary(addRes);
        return CopilotMemoryGitSyncResult(
          attempted: true,
          committed: false,
          pushed: false,
          branch: branch,
          isError: true,
          message: 'No se pudo ejecutar git add en .copilot-memory: $err',
        );
      }

      final diffRes = await runner(
        <String>['diff', '--cached', '--quiet', '--', ...files],
        workingDirectory: repoPath,
        environment: env,
      );
      if (diffRes.exitCode == 0) {
        return CopilotMemoryGitSyncResult(
          attempted: true,
          committed: false,
          pushed: false,
          branch: branch,
          message: 'Sin cambios nuevos en .copilot-memory para commitear.',
        );
      }

      final shortTitle = (title ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
      final truncatedTitle = shortTitle.length > 60
          ? '${shortTitle.substring(0, 60)}…'
          : shortTitle;
      final commitMsg = truncatedTitle.isNotEmpty
          ? 'chore(copilot-memory): aprendizaje WI #$workItemId - $truncatedTitle'
          : 'chore(copilot-memory): aprendizaje WI #$workItemId';

      final commitRes = await runner(
        <String>['commit', '-m', commitMsg, '--', ...files],
        workingDirectory: repoPath,
        environment: env,
      );
      if (commitRes.exitCode != 0) {
        final err = _gitErrorSummary(commitRes);
        return CopilotMemoryGitSyncResult(
          attempted: true,
          committed: false,
          pushed: false,
          branch: branch,
          isError: true,
          message: 'No se pudo crear el commit de aprendizaje: $err',
        );
      }

      final pushRes = await runner(
        const <String>['push'],
        workingDirectory: repoPath,
        environment: env,
      );
      if (pushRes.exitCode != 0) {
        final err = _gitErrorSummary(pushRes);
        return CopilotMemoryGitSyncResult(
          attempted: true,
          committed: true,
          pushed: false,
          branch: branch,
          isError: true,
          message:
              'Commit local creado en ${branch ?? 'repo'}, pero falló git push: $err',
        );
      }

      return CopilotMemoryGitSyncResult(
        attempted: true,
        committed: true,
        pushed: true,
        branch: branch,
        message:
            'Aprendizaje WI #$workItemId guardado y enviado a Git${branch != null && branch.isNotEmpty ? ' (rama $branch)' : ''}.',
      );
    } catch (e) {
      return CopilotMemoryGitSyncResult(
        attempted: true,
        committed: false,
        pushed: false,
        isError: true,
        message: 'Error al sincronizar .copilot-memory con Git: $e',
      );
    }
  }

  static Future<ProcessResult> _defaultGitRunner(
    List<String> args, {
    required String workingDirectory,
    Map<String, String>? environment,
  }) {
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      return Future<ProcessResult>.value(
        ProcessResult(0, 128, '', 'git disabled in FLUTTER_TEST'),
      );
    }
    return Process.run(
      'git',
      args,
      workingDirectory: workingDirectory,
      environment: environment,
      runInShell: false,
    ).timeout(const Duration(seconds: 30));
  }

  static String _gitErrorSummary(ProcessResult res) {
    final err = res.stderr.toString().trim();
    final out = res.stdout.toString().trim();
    final raw = err.isNotEmpty ? err : out;
    if (raw.isEmpty) return 'código ${res.exitCode}';
    final firstLine = raw.split(RegExp(r'\r?\n')).first.trim();
    return firstLine.length > 180
        ? '${firstLine.substring(0, 180)}…'
        : firstLine;
  }

  /// Consulta ligera de `graphify-out/GRAPH_REPORT.md` (KB en vez de MB) para
  /// sugerir hubs/módulos/archivos relacionados con los términos del Work Item.
  Future<List<String>> _queryGraphifyReportHints({
    required String? operationsProjectPath,
    required Set<String> queryTokens,
    required int maxHints,
  }) async {
    final trimmed = operationsProjectPath?.trim() ?? '';
    if (trimmed.isEmpty) return const <String>[];
    final reportFile = File(
      '$trimmed${Platform.pathSeparator}graphify-out'
      '${Platform.pathSeparator}GRAPH_REPORT.md',
    );
    if (!reportFile.existsSync()) return const <String>[];

    try {
      final lines = await reportFile.readAsLines();
      final matches = <({String line, int score})>[];
      for (final raw in lines) {
        final line = raw.trim();
        if (!line.startsWith('- ')) continue;
        final content = line.substring(2).trim();
        if (content.length < 4 || content.length > 220) continue;
        final lower = content.toLowerCase();
        var score = 0;
        for (final token in queryTokens) {
          if (token.length >= 4 && lower.contains(token)) {
            score += token.contains('_') ? 3 : 2;
          }
        }
        if (score > 0) {
          matches.add((line: content, score: score));
        }
      }
      matches.sort((a, b) => b.score.compareTo(a.score));
      final seen = <String>{};
      final result = <String>[];
      for (final m in matches) {
        if (seen.add(m.line.toLowerCase())) {
          result.add(m.line);
          if (result.length >= maxHints) break;
        }
      }
      return result;
    } catch (_) {
      return const <String>[];
    }
  }

  /// Extrae identificadores de objetos Oracle / reglas dinámicas SirWeb
  /// (p. ej. `SIRWEB.BUSCA_POLIZA`, `PKG_EMISION`, `PROC_CALCULO_01`,
  /// `CD_POLIZA`, `TRG_POLIZA_AUD`, etc.).
  @visibleForTesting
  static List<String> extractOracleObjects(String raw) {
    final matches = RegExp(
      r'\b(?:[A-Z][A-Z0-9_]{1,30}\.)?[A-Z][A-Z0-9]*_[A-Z0-9_]{2,40}\b',
    ).allMatches(raw);
    final seen = <String>{};
    final result = <String>[];
    for (final m in matches) {
      final token = m.group(0)!.trim();
      if (token.length < 5) continue;
      // Descartar códigos de error genéricos tipo ORA_00942 o constantes cortas.
      if (token.startsWith('ORA_') || token.startsWith('HTTP_')) continue;
      if (seen.add(token)) {
        result.add(token);
        if (result.length >= 12) break;
      }
    }
    return result;
  }

  /// Lee fichas de memoria por objeto (`.copilot-memory/objects/<OBJ>.md`)
  /// que coincidan con los objetos o tokens del Work Item actual.
  Future<List<String>> _queryObjectMemoryHints({
    required String? operationsProjectPath,
    required List<String> queryObjects,
    required Set<String> queryTokens,
    required int maxHints,
  }) async {
    final memDir = resolveMemoryDirectory(
      operationsProjectPath: operationsProjectPath,
    );
    final objectsDir = Directory(
      '${memDir.path}${Platform.pathSeparator}$objectsFolderName',
    );
    if (!objectsDir.existsSync()) return const <String>[];

    final wantedLower = <String>{
      for (final o in queryObjects) o.toLowerCase(),
      for (final o in queryObjects)
        if (o.contains('.')) o.split('.').last.toLowerCase(),
      for (final t in queryTokens)
        if (t.contains('_') && t.length >= 5) t.toLowerCase(),
    };
    if (wantedLower.isEmpty) return const <String>[];

    try {
      final results = <String>[];
      await for (final entity in objectsDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : '';
        if (!name.toLowerCase().endsWith('.md')) continue;
        final stem = name.substring(0, name.length - 3).toLowerCase();
        final matched = wantedLower.any(
          (w) => stem == w || stem.contains(w) || w.contains(stem),
        );
        if (!matched) continue;
        final content = await entity.readAsString();
        final clean = content.replaceAll(RegExp(r'\s+'), ' ').trim();
        final clipped = clean.length > 260
            ? '${clean.substring(0, 260)}…'
            : clean;
        results.add(clipped);
        if (results.length >= maxHints) break;
      }
      return results;
    } catch (_) {
      return const <String>[];
    }
  }

  /// Búsqueda local ultrarrápida (sin MCP) de archivos en [operationsProjectPath]
  /// cuyo nombre coincida con objetos Oracle mencionados en el Work Item.
  /// Limita el recorrido a un máximo de 600 entradas para mantenerse instantánea.
  Future<List<String>> _findLocalObjectFiles({
    required String? operationsProjectPath,
    required List<String> queryObjects,
    required int maxFiles,
  }) async {
    final rootPath = operationsProjectPath?.trim() ?? '';
    if (rootPath.isEmpty || queryObjects.isEmpty) return const <String>[];
    final rootDir = Directory(rootPath);
    if (!rootDir.existsSync()) return const <String>[];

    final needles = <String>{
      for (final o in queryObjects)
        (o.contains('.') ? o.split('.').last : o).toLowerCase(),
    }.where((n) => n.length >= 5).toList();
    if (needles.isEmpty) return const <String>[];

    final hits = <String>[];
    var scanned = 0;
    const maxEntries = 600;
    final normRoot = rootDir.path.replaceAll('\\', '/');

    try {
      await for (final entity in rootDir.list(
        recursive: true,
        followLinks: false,
      )) {
        scanned++;
        if (scanned > maxEntries) break;
        if (entity is! File) continue;
        final normPath = entity.path.replaceAll('\\', '/');
        if (normPath.contains('/.git/') ||
            normPath.contains('/node_modules/') ||
            normPath.contains('/.copilot-memory/') ||
            normPath.contains('/build/')) {
          continue;
        }
        final fileName = normPath.split('/').last.toLowerCase();
        if (needles.any((n) => fileName.contains(n))) {
          final rel = normPath.startsWith('$normRoot/')
              ? normPath.substring(normRoot.length + 1)
              : normPath;
          hits.add(rel);
          if (hits.length >= maxFiles) break;
        }
      }
    } catch (_) {
      // Ignorar errores de permisos en subdirectorios.
    }
    return hits;
  }

  @visibleForTesting
  static List<String> extractKeywords(String raw) {
    final matches = RegExp(r'[a-zA-Z0-9_áéíóúÁÉÍÓÚñÑ]{3,}').allMatches(raw);
    final freq = <String, int>{};
    for (final m in matches) {
      final token = m.group(0)!.toLowerCase();
      if (_stopWords.contains(token)) continue;
      if (RegExp(r'^\d+$').hasMatch(token)) continue;
      freq[token] = (freq[token] ?? 0) + 1;
    }
    final sorted = freq.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        if (byCount != 0) return byCount;
        return b.key.length.compareTo(a.key.length);
      });
    return sorted.take(24).map((e) => e.key).toList();
  }

  static String _compactSummary(String raw) {
    final trimmed = raw.trim();
    if (trimmed.length <= _maxSummaryChars) return trimmed;
    return '${trimmed.substring(0, _maxSummaryChars)}…';
  }
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

/// Entrada serializada de una imagen inline pegada/arrastrada en Markdown.
class DraftInlineImageEntry {
  final String uri;
  final String fileName;
  final String storageFileName;

  const DraftInlineImageEntry({
    required this.uri,
    required this.fileName,
    required this.storageFileName,
  });

  Map<String, dynamic> toJson() => {
    'uri': uri,
    'fileName': fileName,
    'storageFileName': storageFileName,
  };

  factory DraftInlineImageEntry.fromJson(Map<String, dynamic> json) {
    return DraftInlineImageEntry(
      uri: (json['uri'] as String?) ?? '',
      fileName: (json['fileName'] as String?) ?? 'imagen.png',
      storageFileName: (json['storageFileName'] as String?) ?? '',
    );
  }
}

/// Entrada serializada de un archivo adjunto pendiente del Paso 4.
class DraftAttachmentEntry {
  final String id;
  final String fileName;
  final String comment;
  final String storageFileName;

  const DraftAttachmentEntry({
    required this.id,
    required this.fileName,
    required this.comment,
    required this.storageFileName,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'fileName': fileName,
    'comment': comment,
    'storageFileName': storageFileName,
  };

  factory DraftAttachmentEntry.fromJson(Map<String, dynamic> json) {
    return DraftAttachmentEntry(
      id: (json['id'] as String?) ?? '',
      fileName: (json['fileName'] as String?) ?? 'adjunto.bin',
      comment: (json['comment'] as String?) ?? '',
      storageFileName: (json['storageFileName'] as String?) ?? '',
    );
  }
}

/// Snapshot persistido del asistente de creación de Work Item en Azure DevOps.
class AzureDevOpsCreateWorkItemDraft {
  static const int currentVersion = 1;

  final int version;
  final DateTime savedAt;
  final int currentStep;

  // Paso 1
  final String project;
  final String workItemType;
  final String title;
  final String? initialState;

  // Paso 2
  final String description;
  final String parentId;

  // Paso 3
  final String assignedTo;
  final int? priority;
  final String tags;
  final String iterationPath;
  final String areaPath;

  // Paso 4 & imágenes inline
  final List<DraftInlineImageEntry> inlineImages;
  final int draftImageSeq;
  final List<DraftAttachmentEntry> attachments;
  final int attachmentSeq;

  // Paso 5
  final String customFieldsJson;
  final String comentario;
  final bool notificarInvolucrados;
  final bool createLocalTicket;

  // Binarios reconstruidos desde disco al cargar (no se serializan en JSON)
  final Map<String, Uint8List> inlineImageBytes;
  final Map<String, Uint8List> attachmentBytes;
  final int missingBinaryCount;

  const AzureDevOpsCreateWorkItemDraft({
    this.version = currentVersion,
    required this.savedAt,
    required this.currentStep,
    required this.project,
    required this.workItemType,
    required this.title,
    this.initialState,
    this.description = '',
    this.parentId = '',
    this.assignedTo = '',
    this.priority = 2,
    this.tags = '',
    this.iterationPath = '',
    this.areaPath = '',
    this.inlineImages = const [],
    this.draftImageSeq = 0,
    this.attachments = const [],
    this.attachmentSeq = 0,
    this.customFieldsJson = '',
    this.comentario = '',
    this.notificarInvolucrados = true,
    this.createLocalTicket = false,
    this.inlineImageBytes = const {},
    this.attachmentBytes = const {},
    this.missingBinaryCount = 0,
  });

  bool get hasMeaningfulContent {
    return title.trim().isNotEmpty ||
        description.trim().isNotEmpty ||
        parentId.trim().isNotEmpty ||
        customFieldsJson.trim().isNotEmpty ||
        comentario.trim().isNotEmpty ||
        inlineImages.isNotEmpty ||
        attachments.isNotEmpty ||
        (initialState != null && initialState!.trim().isNotEmpty) ||
        currentStep > 0 ||
        createLocalTicket ||
        !notificarInvolucrados;
  }

  Map<String, dynamic> toJson() => {
    'version': version,
    'savedAt': savedAt.toIso8601String(),
    'currentStep': currentStep,
    'project': project,
    'workItemType': workItemType,
    'title': title,
    'initialState': initialState,
    'description': description,
    'parentId': parentId,
    'assignedTo': assignedTo,
    'priority': priority,
    'tags': tags,
    'iterationPath': iterationPath,
    'areaPath': areaPath,
    'inlineImages': inlineImages.map((e) => e.toJson()).toList(),
    'draftImageSeq': draftImageSeq,
    'attachments': attachments.map((e) => e.toJson()).toList(),
    'attachmentSeq': attachmentSeq,
    'customFieldsJson': customFieldsJson,
    'comentario': comentario,
    'notificarInvolucrados': notificarInvolucrados,
    'createLocalTicket': createLocalTicket,
  };

  factory AzureDevOpsCreateWorkItemDraft.fromJson(
    Map<String, dynamic> json, {
    Map<String, Uint8List> inlineImageBytes = const {},
    Map<String, Uint8List> attachmentBytes = const {},
    int missingBinaryCount = 0,
  }) {
    final rawSavedAt = json['savedAt'] as String?;
    final parsedSavedAt = rawSavedAt != null
        ? DateTime.tryParse(rawSavedAt) ?? DateTime.now()
        : DateTime.now();

    final rawStep = (json['currentStep'] as num?)?.toInt() ?? 0;
    final clampedStep = rawStep.clamp(0, 4);

    final rawInline = json['inlineImages'];
    final inlineImages = <DraftInlineImageEntry>[];
    if (rawInline is List) {
      for (final item in rawInline) {
        if (item is Map) {
          final entry = DraftInlineImageEntry.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (entry.uri.isNotEmpty && entry.storageFileName.isNotEmpty) {
            inlineImages.add(entry);
          }
        }
      }
    }

    final rawAttachments = json['attachments'];
    final attachments = <DraftAttachmentEntry>[];
    if (rawAttachments is List) {
      for (final item in rawAttachments) {
        if (item is Map) {
          final entry = DraftAttachmentEntry.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (entry.id.isNotEmpty && entry.storageFileName.isNotEmpty) {
            attachments.add(entry);
          }
        }
      }
    }

    final rawState = (json['initialState'] as String?)?.trim();
    return AzureDevOpsCreateWorkItemDraft(
      version: (json['version'] as num?)?.toInt() ?? currentVersion,
      savedAt: parsedSavedAt,
      currentStep: clampedStep,
      project: (json['project'] as String?) ?? 'SirWeb',
      workItemType: (json['workItemType'] as String?) ?? '',
      title: (json['title'] as String?) ?? '',
      initialState: (rawState == null || rawState.isEmpty) ? null : rawState,
      description: (json['description'] as String?) ?? '',
      parentId: (json['parentId'] as String?) ?? '',
      assignedTo: (json['assignedTo'] as String?) ?? '',
      priority: (json['priority'] as num?)?.toInt(),
      tags: (json['tags'] as String?) ?? '',
      iterationPath: (json['iterationPath'] as String?) ?? '',
      areaPath: (json['areaPath'] as String?) ?? '',
      inlineImages: inlineImages,
      draftImageSeq: (json['draftImageSeq'] as num?)?.toInt() ?? 0,
      attachments: attachments,
      attachmentSeq: (json['attachmentSeq'] as num?)?.toInt() ?? 0,
      customFieldsJson: (json['customFieldsJson'] as String?) ?? '',
      comentario: (json['comentario'] as String?) ?? '',
      notificarInvolucrados: (json['notificarInvolucrados'] as bool?) ?? true,
      createLocalTicket: (json['createLocalTicket'] as bool?) ?? false,
      inlineImageBytes: inlineImageBytes,
      attachmentBytes: attachmentBytes,
      missingBinaryCount: missingBinaryCount,
    );
  }
}

/// Persiste el borrador completo del asistente de creación de Work Item:
/// - Campos y metadatos en `SharedPreferences` (`azure_devops_create_wi_draft_v1`)
/// - Binarios (imágenes inline de Markdown y adjuntos del Paso 4) en una
///   carpeta local persistente de la aplicación.
class AzureDevOpsCreateWorkItemDraftService {
  AzureDevOpsCreateWorkItemDraftService._();

  static final AzureDevOpsCreateWorkItemDraftService instance =
      AzureDevOpsCreateWorkItemDraftService._();

  static const String prefKey = 'azure_devops_create_wi_draft_v1';

  Directory? _storageDirOverride;

  /// Permite aislar el directorio de binarios en pruebas unitarias y de widgets.
  void setStorageDirectoryForTesting(Directory? directory) {
    _storageDirOverride = directory;
  }

  Directory _resolveStorageDirectory() {
    if (_storageDirOverride != null) {
      return _storageDirOverride!;
    }
    final sep = Platform.pathSeparator;
    final env = Platform.environment;
    String? basePath;
    if (Platform.isWindows) {
      basePath = env['LOCALAPPDATA'] ?? env['APPDATA'];
    } else if (Platform.isMacOS) {
      final home = env['HOME'];
      if (home != null && home.isNotEmpty) {
        basePath = '$home/Library/Application Support';
      }
    } else {
      basePath = env['XDG_DATA_HOME'] ??
          ((env['HOME'] != null && env['HOME']!.isNotEmpty)
              ? '${env['HOME']}/.local/share'
              : null);
    }

    if (basePath != null && basePath.trim().isNotEmpty) {
      return Directory(
        '$basePath${sep}proc_dynamic_sirweb${sep}drafts${sep}create_wi',
      );
    }
    return Directory(
      '${Directory.systemTemp.path}${sep}proc_dynamic_sirweb_create_wi_draft',
    );
  }

  static String buildStorageFileName(String prefix, String key, String fileName) {
    final safeKey = key.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
    final extMatch = RegExp(r'\.[A-Za-z0-9]{1,8}$').firstMatch(fileName.trim());
    final ext = extMatch != null ? extMatch.group(0)!.toLowerCase() : '.bin';
    return '${prefix}_$safeKey$ext';
  }

  Future<AzureDevOpsCreateWorkItemDraft?> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefKey);
      if (raw == null || raw.trim().isEmpty) return null;

      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      final baseDraft = AzureDevOpsCreateWorkItemDraft.fromJson(map);

      final dir = _resolveStorageDirectory();
      final sep = Platform.pathSeparator;
      final inlineBytes = <String, Uint8List>{};
      final attachmentBytes = <String, Uint8List>{};
      final validInlineImages = <DraftInlineImageEntry>[];
      final validAttachments = <DraftAttachmentEntry>[];
      var missingCount = 0;

      for (final img in baseDraft.inlineImages) {
        final file = File('${dir.path}$sep${img.storageFileName}');
        if (file.existsSync()) {
          try {
            final bytes = file.readAsBytesSync();
            if (bytes.isNotEmpty) {
              inlineBytes[img.uri] = bytes;
              validInlineImages.add(img);
              continue;
            }
          } catch (_) {}
        }
        missingCount++;
      }

      for (final att in baseDraft.attachments) {
        final file = File('${dir.path}$sep${att.storageFileName}');
        if (file.existsSync()) {
          try {
            final bytes = file.readAsBytesSync();
            if (bytes.isNotEmpty) {
              attachmentBytes[att.id] = bytes;
              validAttachments.add(att);
              continue;
            }
          } catch (_) {}
        }
        missingCount++;
      }

      return AzureDevOpsCreateWorkItemDraft(
        version: baseDraft.version,
        savedAt: baseDraft.savedAt,
        currentStep: baseDraft.currentStep,
        project: baseDraft.project,
        workItemType: baseDraft.workItemType,
        title: baseDraft.title,
        initialState: baseDraft.initialState,
        description: baseDraft.description,
        parentId: baseDraft.parentId,
        assignedTo: baseDraft.assignedTo,
        priority: baseDraft.priority,
        tags: baseDraft.tags,
        iterationPath: baseDraft.iterationPath,
        areaPath: baseDraft.areaPath,
        inlineImages: validInlineImages,
        draftImageSeq: baseDraft.draftImageSeq,
        attachments: validAttachments,
        attachmentSeq: baseDraft.attachmentSeq,
        customFieldsJson: baseDraft.customFieldsJson,
        comentario: baseDraft.comentario,
        notificarInvolucrados: baseDraft.notificarInvolucrados,
        createLocalTicket: baseDraft.createLocalTicket,
        inlineImageBytes: inlineBytes,
        attachmentBytes: attachmentBytes,
        missingBinaryCount: missingCount,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> save(
    AzureDevOpsCreateWorkItemDraft draft, {
    Map<String, Uint8List> inlineImageBytes = const {},
    Map<String, Uint8List> attachmentBytes = const {},
  }) async {
    try {
      final dir = _resolveStorageDirectory();
      final sep = Platform.pathSeparator;
      final referencedFiles = <String>{};

      final hasBinaries =
          draft.inlineImages.isNotEmpty || draft.attachments.isNotEmpty;
      if (hasBinaries && !dir.existsSync()) {
        dir.createSync(recursive: true);
      }

      for (final img in draft.inlineImages) {
        referencedFiles.add(img.storageFileName);
        final bytes = inlineImageBytes[img.uri];
        if (bytes == null || bytes.isEmpty) continue;
        final file = File('${dir.path}$sep${img.storageFileName}');
        if (!file.existsSync() || file.lengthSync() != bytes.length) {
          file.writeAsBytesSync(bytes, flush: true);
        }
      }

      for (final att in draft.attachments) {
        referencedFiles.add(att.storageFileName);
        final bytes = attachmentBytes[att.id];
        if (bytes == null || bytes.isEmpty) continue;
        final file = File('${dir.path}$sep${att.storageFileName}');
        if (!file.existsSync() || file.lengthSync() != bytes.length) {
          file.writeAsBytesSync(bytes, flush: true);
        }
      }

      // Eliminar archivos binarios huérfanos que ya no pertenecen al borrador
      if (dir.existsSync()) {
        try {
          for (final entity in dir.listSync(followLinks: false)) {
            if (entity is File) {
              final name = entity.uri.pathSegments.isNotEmpty
                  ? entity.uri.pathSegments.last
                  : entity.path.split(sep).last;
              if (!referencedFiles.contains(name)) {
                try {
                  entity.deleteSync();
                } catch (_) {}
              }
            }
          }
        } catch (_) {}
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefKey, jsonEncode(draft.toJson()));
    } catch (_) {
      // Silencioso: la persistencia del borrador nunca debe interrumpir al usuario.
    }
  }

  Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(prefKey);
    } catch (_) {}

    try {
      final dir = _resolveStorageDirectory();
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    } catch (_) {}
  }
}

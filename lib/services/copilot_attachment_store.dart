import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/copilot_models.dart';

/// Excepción controlada al validar o persistir archivos adjuntos de Copilot.
class CopilotAttachmentException implements Exception {
  final String message;

  const CopilotAttachmentException(this.message);

  @override
  String toString() => message;
}

/// Persiste localmente las imágenes y archivos adjuntados en el chat de Copilot
/// por Work Item.
///
/// Los archivos se guardan en `%LOCALAPPDATA%/proc_dynamic_sirweb/copilot_attachments/wi_<id>/`
/// (con respaldo en `APPDATA` / `HOME` / `Directory.systemTemp`).
class CopilotAttachmentStore {
  CopilotAttachmentStore._();
  static final CopilotAttachmentStore instance = CopilotAttachmentStore._();

  static const String folderName = 'copilot_attachments';

  /// Tamaño máximo por imagen: 10 MB.
  static const int maxImageBytes = 10 * 1024 * 1024;

  /// Tamaño máximo por archivo general: 20 MB.
  static const int maxFileBytes = 20 * 1024 * 1024;

  /// Máximo de imágenes adjuntas por mensaje (alias mantenido por compatibilidad).
  static const int maxImagesPerMessage = 4;

  /// Máximo de archivos/imágenes adjuntos por mensaje.
  static const int maxAttachmentsPerMessage = 6;

  /// Límite de tamaño para incrustar inline el contenido de archivos de texto
  /// pequeños en el prompt (32 KB). Los archivos mayores se referencian solo
  /// por ruta local para que Copilot los lea con sus herramientas.
  static const int maxInlineTextBytes = 32 * 1024;

  /// Extensiones de imagen aceptadas (en minúsculas, sin punto).
  static const List<String> allowedExtensions = <String>[
    'png',
    'jpg',
    'jpeg',
    'gif',
    'webp',
    'bmp',
  ];

  static const Map<String, String> _imageExtensionToMime = <String, String>{
    'png': 'image/png',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'gif': 'image/gif',
    'webp': 'image/webp',
    'bmp': 'image/bmp',
  };

  static const Map<String, String> _otherExtensionToMime = <String, String>{
    'txt': 'text/plain',
    'log': 'text/plain',
    'sql': 'application/sql',
    'pks': 'text/plain',
    'pkb': 'text/plain',
    'prc': 'text/plain',
    'fnc': 'text/plain',
    'trg': 'text/plain',
    'vw': 'text/plain',
    'pls': 'text/plain',
    'plsql': 'text/plain',
    'md': 'text/markdown',
    'markdown': 'text/markdown',
    'json': 'application/json',
    'xml': 'application/xml',
    'yaml': 'application/x-yaml',
    'yml': 'application/x-yaml',
    'csv': 'text/csv',
    'tsv': 'text/tab-separated-values',
    'html': 'text/html',
    'htm': 'text/html',
    'css': 'text/css',
    'js': 'text/javascript',
    'ts': 'text/typescript',
    'dart': 'text/x-dart',
    'cs': 'text/x-csharp',
    'java': 'text/x-java-source',
    'py': 'text/x-python',
    'ps1': 'text/plain',
    'sh': 'text/x-shellscript',
    'bat': 'text/plain',
    'cmd': 'text/plain',
    'ini': 'text/plain',
    'cfg': 'text/plain',
    'conf': 'text/plain',
    'properties': 'text/plain',
    'diff': 'text/x-diff',
    'patch': 'text/x-diff',
    'pdf': 'application/pdf',
    'doc': 'application/msword',
    'docx':
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls': 'application/vnd.ms-excel',
    'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'ppt': 'application/vnd.ms-powerpoint',
    'pptx':
        'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'zip': 'application/zip',
    'gz': 'application/gzip',
    'tar': 'application/x-tar',
    '7z': 'application/x-7z-compressed',
    'rar': 'application/vnd.rar',
  };

  static const Set<String> _textExtensions = <String>{
    'txt',
    'log',
    'sql',
    'pks',
    'pkb',
    'prc',
    'fnc',
    'trg',
    'vw',
    'pls',
    'plsql',
    'md',
    'markdown',
    'json',
    'xml',
    'yaml',
    'yml',
    'csv',
    'tsv',
    'html',
    'htm',
    'css',
    'js',
    'ts',
    'dart',
    'cs',
    'java',
    'py',
    'ps1',
    'sh',
    'bat',
    'cmd',
    'ini',
    'cfg',
    'conf',
    'properties',
    'env',
    'diff',
    'patch',
  };

  /// Permite sobrescribir la carpeta raíz en pruebas unitarias.
  Directory? rootDirectoryOverride;

  int _sequence = 0;

  /// Resuelve la carpeta raíz donde se guardan todos los adjuntos de Copilot.
  Directory resolveRootDirectory() {
    final override = rootDirectoryOverride;
    if (override != null) return override;
    final base =
        Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['APPDATA'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    return Directory(
      '$base${Platform.pathSeparator}proc_dynamic_sirweb'
      '${Platform.pathSeparator}$folderName',
    );
  }

  /// Resuelve la subcarpeta de adjuntos para [workItemId].
  Directory resolveConversationDirectory(int workItemId) {
    final root = resolveRootDirectory();
    return Directory('${root.path}${Platform.pathSeparator}wi_$workItemId');
  }

  /// Extrae la extensión en minúsculas sin punto de [fileName].
  static String extensionOf(String fileName) {
    final trimmed = fileName.trim();
    final dot = trimmed.lastIndexOf('.');
    if (dot < 0 || dot == trimmed.length - 1) return '';
    return trimmed.substring(dot + 1).toLowerCase();
  }

  /// Indica si [fileName] tiene una extensión de imagen soportada.
  static bool isSupportedImageFileName(String fileName) =>
      mimeTypeForFileName(fileName) != null;

  /// Indica si [fileName] corresponde a un archivo de texto/código legible.
  static bool isTextLikeFileName(String fileName) =>
      _textExtensions.contains(extensionOf(fileName));

  /// Devuelve el MIME type si [fileName] es una imagen soportada, o `null`.
  static String? mimeTypeForFileName(String fileName) {
    final ext = extensionOf(fileName);
    if (ext.isEmpty) return null;
    return _imageExtensionToMime[ext];
  }

  /// Devuelve el MIME type para cualquier archivo (imágenes, texto, código,
  /// PDF, Office, etc.), usando `application/octet-stream` como respaldo.
  static String mimeTypeForAnyFileName(String fileName) {
    final ext = extensionOf(fileName);
    if (ext.isEmpty) return 'application/octet-stream';
    return _imageExtensionToMime[ext] ??
        _otherExtensionToMime[ext] ??
        'application/octet-stream';
  }

  /// Tamaño máximo permitido para [fileName] (10 MB imágenes, 20 MB otros).
  static int maxBytesForFileName(String fileName) =>
      isSupportedImageFileName(fileName) ? maxImageBytes : maxFileBytes;

  /// Valida y persiste una imagen en disco para [workItemId].
  Future<CopilotImageAttachment> saveImage({
    required int workItemId,
    required String fileName,
    required Uint8List bytes,
  }) async {
    if (bytes.isEmpty) {
      throw const CopilotAttachmentException(
        'La imagen seleccionada está vacía.',
      );
    }
    if (bytes.length > maxImageBytes) {
      final mb = (bytes.length / (1024 * 1024)).toStringAsFixed(1);
      final maxMb = (maxImageBytes / (1024 * 1024)).toStringAsFixed(0);
      throw CopilotAttachmentException(
        'La imagen "$fileName" ($mb MB) supera el límite de $maxMb MB.',
      );
    }

    final safeDisplayName = _sanitizeDisplayName(fileName);
    final mimeType = mimeTypeForFileName(safeDisplayName);
    if (mimeType == null) {
      throw CopilotAttachmentException(
        'Formato no soportado para "$fileName". '
        'Usa PNG, JPG, GIF, WEBP o BMP.',
      );
    }

    return _persistAttachment(
      workItemId: workItemId,
      safeDisplayName: safeDisplayName,
      mimeType: mimeType,
      bytes: bytes,
      prefix: 'img',
    );
  }

  /// Valida y persiste cualquier archivo (imagen, código, SQL, log, PDF, etc.)
  /// en disco para [workItemId].
  Future<CopilotImageAttachment> saveFile({
    required int workItemId,
    required String fileName,
    required Uint8List bytes,
  }) async {
    if (bytes.isEmpty) {
      throw CopilotAttachmentException('El archivo "$fileName" está vacío.');
    }
    final isImg = isSupportedImageFileName(fileName);
    final limit = isImg ? maxImageBytes : maxFileBytes;
    if (bytes.length > limit) {
      final mb = (bytes.length / (1024 * 1024)).toStringAsFixed(1);
      final maxMb = (limit / (1024 * 1024)).toStringAsFixed(0);
      throw CopilotAttachmentException(
        'El archivo "$fileName" ($mb MB) supera el límite de $maxMb MB.',
      );
    }

    final safeDisplayName = _sanitizeDisplayName(
      fileName,
      fallbackName: isImg ? 'imagen.png' : 'archivo.bin',
    );
    final mimeType = mimeTypeForAnyFileName(safeDisplayName);

    return _persistAttachment(
      workItemId: workItemId,
      safeDisplayName: safeDisplayName,
      mimeType: mimeType,
      bytes: bytes,
      prefix: isImg ? 'img' : 'att',
    );
  }

  Future<CopilotImageAttachment> _persistAttachment({
    required int workItemId,
    required String safeDisplayName,
    required String mimeType,
    required Uint8List bytes,
    required String prefix,
  }) async {
    final dir = resolveConversationDirectory(workItemId);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    _sequence++;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final id = '${prefix}_${stamp}_$_sequence';
    final diskName = '${id}_$safeDisplayName';
    final file = File('${dir.path}${Platform.pathSeparator}$diskName');
    await file.writeAsBytes(bytes, flush: true);

    return CopilotImageAttachment(
      id: id,
      fileName: safeDisplayName,
      mimeType: mimeType,
      localPath: file.path,
      sizeBytes: bytes.length,
    );
  }

  /// Lee el texto UTF-8 de un archivo de texto/código si su tamaño no supera
  /// [maxInlineTextBytes]. Retorna `null` para binarios o archivos grandes.
  Future<String?> readInlineText(CopilotImageAttachment attachment) async {
    if (attachment.isImage) return null;
    if (!isTextLikeFileName(attachment.fileName)) return null;
    if (attachment.sizeBytes > maxInlineTextBytes) return null;
    final bytes = await readBytes(attachment);
    if (bytes == null || bytes.isEmpty || bytes.length > maxInlineTextBytes) {
      return null;
    }
    // Evitar archivos con bytes NUL (binarios disfrazados).
    if (bytes.contains(0)) return null;
    try {
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  /// Lee los bytes de un adjunto si el archivo sigue existiendo en disco.
  Future<Uint8List?> readBytes(CopilotImageAttachment attachment) async {
    final path = attachment.localPath.trim();
    if (path.isEmpty) return null;
    final file = File(path);
    if (!await file.exists()) return null;
    try {
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  /// Elimina todos los adjuntos persistidos de un [workItemId].
  Future<void> deleteConversationAttachments(int workItemId) async {
    try {
      final dir = resolveConversationDirectory(workItemId);
      if (!dir.existsSync()) return;
      await dir.delete(recursive: true);
    } catch (_) {
      // No bloquear la limpieza del historial si algún archivo está bloqueado.
    }
  }

  /// Elimina archivos huérfanos en la carpeta de [workItemId] que ya no estén
  /// referenciados en [keepLocalPaths] (p. ej. tras recortar el historial a 50
  /// mensajes o hacer rewind). Retorna la cantidad de archivos eliminados.
  Future<int> pruneOrphanedAttachments(
    int workItemId, {
    required Set<String> keepLocalPaths,
  }) async {
    final dir = resolveConversationDirectory(workItemId);
    if (!dir.existsSync()) return 0;

    final normalizedKeep = keepLocalPaths
        .map((p) => p.trim().toLowerCase())
        .where((p) => p.isNotEmpty)
        .toSet();

    var deleted = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (!normalizedKeep.contains(entity.path.trim().toLowerCase())) {
          try {
            await entity.delete();
            deleted++;
          } catch (_) {}
        }
      }
      // Si la carpeta quedó vacía, eliminarla también.
      if (normalizedKeep.isEmpty) {
        final hasAny = await dir.list(followLinks: false).any((_) => true);
        if (!hasAny) {
          await dir.delete();
        }
      }
    } catch (_) {}
    return deleted;
  }

  /// Elimina un archivo adjunto puntual (p. ej. al descartar un turno).
  Future<void> deleteAttachment(CopilotImageAttachment attachment) async {
    final path = attachment.localPath.trim();
    if (path.isEmpty) return;
    try {
      final file = File(path);
      if (!file.existsSync()) return;
      await file.delete();
    } catch (_) {}
  }

  /// Formatea un tamaño en bytes de forma legible (B, KB, MB).
  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static String _sanitizeDisplayName(
    String raw, {
    String fallbackName = 'imagen.png',
  }) {
    final trimmed = raw.trim();
    final baseName = trimmed.split(RegExp(r'[/\\]')).last;
    final cleaned = baseName
        .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_')
        .replaceAll(RegExp(r'_+'), '_');
    if (cleaned.isEmpty) return fallbackName;
    if (cleaned.length > 80) {
      final dot = cleaned.lastIndexOf('.');
      if (dot > 0 && dot < cleaned.length - 1) {
        final ext = cleaned.substring(dot);
        final stem = cleaned.substring(0, 80 - ext.length);
        return '$stem$ext';
      }
      return cleaned.substring(0, 80);
    }
    return cleaned;
  }
}

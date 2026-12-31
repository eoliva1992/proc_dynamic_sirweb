import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../models/copilot_models.dart';
import '../../services/copilot_attachment_store.dart';

/// Estilo visual (ícono, color de acento y etiqueta corta) según extensión.
class CopilotAttachmentVisualStyle {
  final IconData icon;
  final Color color;
  final String badgeLabel;

  const CopilotAttachmentVisualStyle({
    required this.icon,
    required this.color,
    required this.badgeLabel,
  });

  static CopilotAttachmentVisualStyle forFileName(
    String fileName,
    ColorScheme cs, {
    required bool isDark,
  }) {
    final ext = CopilotAttachmentStore.extensionOf(fileName);
    switch (ext) {
      case 'sql':
      case 'pks':
      case 'pkb':
      case 'prc':
      case 'fnc':
      case 'trg':
      case 'vw':
      case 'pls':
      case 'plsql':
        return CopilotAttachmentVisualStyle(
          icon: Icons.storage_rounded,
          color: isDark ? const Color(0xFF7CB7FF) : const Color(0xFF1565C0),
          badgeLabel: ext.toUpperCase(),
        );
      case 'pdf':
        return CopilotAttachmentVisualStyle(
          icon: Icons.picture_as_pdf_rounded,
          color: isDark ? const Color(0xFFFF8A80) : const Color(0xFFC62828),
          badgeLabel: 'PDF',
        );
      case 'xls':
      case 'xlsx':
      case 'csv':
      case 'tsv':
        return CopilotAttachmentVisualStyle(
          icon: Icons.table_chart_rounded,
          color: isDark ? const Color(0xFF81C784) : const Color(0xFF2E7D32),
          badgeLabel: ext.toUpperCase(),
        );
      case 'json':
      case 'xml':
      case 'yaml':
      case 'yml':
        return CopilotAttachmentVisualStyle(
          icon: Icons.data_object_rounded,
          color: isDark ? const Color(0xFFFFCA62) : const Color(0xFFEF6C00),
          badgeLabel: ext.toUpperCase(),
        );
      case 'dart':
      case 'cs':
      case 'js':
      case 'ts':
      case 'java':
      case 'py':
      case 'ps1':
      case 'sh':
      case 'html':
      case 'css':
        return CopilotAttachmentVisualStyle(
          icon: Icons.code_rounded,
          color: isDark ? const Color(0xFFCE93D8) : const Color(0xFF6A1B9A),
          badgeLabel: ext.toUpperCase(),
        );
      case 'doc':
      case 'docx':
        return CopilotAttachmentVisualStyle(
          icon: Icons.article_rounded,
          color: isDark ? const Color(0xFF64B5F6) : const Color(0xFF1976D2),
          badgeLabel: ext.toUpperCase(),
        );
      case 'md':
      case 'markdown':
      case 'txt':
      case 'log':
      case 'ini':
      case 'cfg':
      case 'conf':
      case 'diff':
      case 'patch':
        return CopilotAttachmentVisualStyle(
          icon: Icons.description_rounded,
          color: isDark ? const Color(0xFF80CBC4) : const Color(0xFF00695C),
          badgeLabel: ext.toUpperCase(),
        );
      case 'zip':
      case 'gz':
      case 'tar':
      case '7z':
      case 'rar':
        return CopilotAttachmentVisualStyle(
          icon: Icons.folder_zip_rounded,
          color: isDark ? const Color(0xFFBCAAA4) : const Color(0xFF5D4037),
          badgeLabel: ext.toUpperCase(),
        );
      default:
        return CopilotAttachmentVisualStyle(
          icon: Icons.insert_drive_file_rounded,
          color: cs.primary,
          badgeLabel: ext.isEmpty ? 'FILE' : ext.toUpperCase(),
        );
    }
  }
}

/// Overlay moderno sobre toda la ventana del chat cuando el usuario arrastra
/// imágenes o archivos hacia Copilot.
class CopilotDropOverlay extends StatelessWidget {
  final ColorScheme cs;
  final bool isDark;
  final int maxAttachments;

  const CopilotDropOverlay({
    super.key,
    required this.cs,
    required this.isDark,
    required this.maxAttachments,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          decoration: BoxDecoration(
            color: (isDark ? cs.surface : cs.surfaceContainerLowest).withValues(
              alpha: 0.88,
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: cs.primary, width: 2.2),
          ),
          child: Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 360),
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
              decoration: BoxDecoration(
                color: cs.primaryContainer.withValues(
                  alpha: isDark ? 0.45 : 0.72,
                ),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: cs.primary.withValues(alpha: 0.45),
                  width: 1.2,
                ),
                boxShadow: [
                  BoxShadow(
                    color: cs.primary.withValues(alpha: isDark ? 0.22 : 0.14),
                    blurRadius: 24,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: isDark ? 0.22 : 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.cloud_upload_outlined,
                      size: 28,
                      color: cs.primary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Suelta aquí para adjuntar',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Imágenes, SQL, logs, JSON, PDF, Excel y más\n(hasta $maxAttachments adjuntos por mensaje)',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11.8,
                      height: 1.4,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Tarjeta interactiva para un adjunto pendiente en el compositor.
class CopilotPendingAttachmentTile extends StatefulWidget {
  final String itemId;
  final String fileName;
  final Uint8List bytes;
  final bool isImage;
  final bool canRemove;
  final VoidCallback onPreview;
  final VoidCallback onRemove;

  const CopilotPendingAttachmentTile({
    super.key,
    required this.itemId,
    required this.fileName,
    required this.bytes,
    required this.isImage,
    required this.canRemove,
    required this.onPreview,
    required this.onRemove,
  });

  @override
  State<CopilotPendingAttachmentTile> createState() =>
      _CopilotPendingAttachmentTileState();
}

class _CopilotPendingAttachmentTileState
    extends State<CopilotPendingAttachmentTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sizeLabel = CopilotAttachmentStore.formatBytes(widget.bytes.length);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Tooltip(
            message: '${widget.fileName} ($sizeLabel)\nClic para previsualizar',
            child: InkWell(
              key: ValueKey('work_item_copilot_pending_img_${widget.itemId}'),
              onTap: widget.onPreview,
              borderRadius: BorderRadius.circular(10),
              child: widget.isImage
                  ? _buildImageCard(cs, sizeLabel)
                  : _buildFileCard(cs, isDark, sizeLabel),
            ),
          ),
          if (widget.canRemove)
            Positioned(
              top: -5,
              right: -5,
              child: Tooltip(
                message: 'Quitar adjunto',
                child: Material(
                  color: _hovered
                      ? cs.error
                      : (isDark
                            ? cs.surfaceContainerHighest
                            : cs.inverseSurface.withValues(alpha: 0.82)),
                  shape: const CircleBorder(),
                  elevation: 2,
                  child: InkWell(
                    key: ValueKey(
                      'work_item_copilot_remove_img_${widget.itemId}',
                    ),
                    onTap: widget.onRemove,
                    customBorder: const CircleBorder(),
                    child: SizedBox(
                      width: 19,
                      height: 19,
                      child: Icon(
                        Icons.close_rounded,
                        size: 12,
                        color: _hovered
                            ? cs.onError
                            : (isDark ? cs.onSurface : cs.onInverseSurface),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildImageCard(ColorScheme cs, String sizeLabel) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      width: 72,
      height: 72,
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _hovered
              ? cs.primary
              : cs.outlineVariant.withValues(alpha: 0.7),
          width: _hovered ? 1.4 : 1.0,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Image.memory(
            widget.bytes,
            fit: BoxFit.cover,
            cacheWidth: 200,
            errorBuilder: (context, error, stack) => Center(
              child: Icon(
                Icons.broken_image_outlined,
                size: 22,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          if (_hovered)
            Container(
              color: Colors.black.withValues(alpha: 0.32),
              child: const Center(
                child: Icon(
                  Icons.zoom_in_rounded,
                  size: 20,
                  color: Colors.white,
                ),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.72),
                  ],
                ),
              ),
              child: Text(
                sizeLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 9,
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFileCard(ColorScheme cs, bool isDark, String sizeLabel) {
    final style = CopilotAttachmentVisualStyle.forFileName(
      widget.fileName,
      cs,
      isDark: isDark,
    );
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      constraints: const BoxConstraints(maxWidth: 215, minHeight: 50),
      padding: const EdgeInsets.fromLTRB(8, 7, 11, 7),
      decoration: BoxDecoration(
        color: _hovered
            ? style.color.withValues(alpha: isDark ? 0.16 : 0.1)
            : cs.surfaceContainerHighest.withValues(
                alpha: isDark ? 0.55 : 0.75,
              ),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _hovered
              ? style.color.withValues(alpha: 0.75)
              : cs.outlineVariant.withValues(alpha: 0.65),
          width: _hovered ? 1.3 : 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: style.color.withValues(alpha: isDark ? 0.2 : 0.13),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(style.icon, size: 18, color: style.color),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.4,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: style.color.withValues(
                          alpha: isDark ? 0.22 : 0.14,
                        ),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        style.badgeLabel,
                        style: TextStyle(
                          fontSize: 8.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.2,
                          color: style.color,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      sizeLabel,
                      style: TextStyle(
                        fontSize: 9.8,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Tarjeta interactiva para un adjunto persistido dentro de una burbuja de chat.
class CopilotMessageAttachmentTile extends StatefulWidget {
  final CopilotImageAttachment attachment;
  final VoidCallback onPreview;

  const CopilotMessageAttachmentTile({
    super.key,
    required this.attachment,
    required this.onPreview,
  });

  @override
  State<CopilotMessageAttachmentTile> createState() =>
      _CopilotMessageAttachmentTileState();
}

class _CopilotMessageAttachmentTileState
    extends State<CopilotMessageAttachmentTile> {
  bool _hovered = false;
  bool _fileExists = true;

  @override
  void initState() {
    super.initState();
    _checkFileExists();
  }

  @override
  void didUpdateWidget(covariant CopilotMessageAttachmentTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.localPath != widget.attachment.localPath) {
      _checkFileExists();
    }
  }

  Future<void> _checkFileExists() async {
    final path = widget.attachment.localPath.trim();
    if (path.isEmpty) {
      if (_fileExists && mounted) setState(() => _fileExists = false);
      return;
    }
    final exists = await File(path).exists();
    if (mounted && exists != _fileExists) {
      setState(() => _fileExists = exists);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final att = widget.attachment;
    final file = File(att.localPath);
    final exists = att.localPath.isNotEmpty && _fileExists;
    final sizeLabel = CopilotAttachmentStore.formatBytes(att.sizeBytes);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Tooltip(
        message: exists
            ? '${att.fileName} ($sizeLabel)\nClic para abrir vista previa'
            : '${att.fileName} — archivo local no disponible',
        child: InkWell(
          key: ValueKey('work_item_copilot_msg_att_${att.id}'),
          onTap: widget.onPreview,
          borderRadius: BorderRadius.circular(10),
          child: att.isImage
              ? _buildImageTile(cs, isDark, file, exists, sizeLabel)
              : _buildFileTile(cs, isDark, exists, sizeLabel),
        ),
      ),
    );
  }

  Widget _buildImageTile(
    ColorScheme cs,
    bool isDark,
    File file,
    bool exists,
    String sizeLabel,
  ) {
    final att = widget.attachment;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      width: 144,
      height: 98,
      decoration: BoxDecoration(
        color: cs.surface.withValues(alpha: isDark ? 0.6 : 0.9),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _hovered
              ? cs.primary
              : cs.outlineVariant.withValues(alpha: 0.65),
          width: _hovered ? 1.4 : 1.0,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (exists)
            Image.file(
              file,
              fit: BoxFit.cover,
              cacheWidth: 320,
              errorBuilder: (context, error, stack) => Center(
                child: Icon(
                  Icons.broken_image_outlined,
                  size: 26,
                  color: cs.onSurfaceVariant,
                ),
              ),
            )
          else
            Center(
              child: Icon(
                Icons.image_not_supported_outlined,
                size: 26,
                color: cs.onSurfaceVariant,
              ),
            ),
          if (_hovered && exists)
            Container(
              color: Colors.black.withValues(alpha: 0.28),
              child: const Center(
                child: Icon(
                  Icons.zoom_in_rounded,
                  size: 24,
                  color: Colors.white,
                ),
              ),
            ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(7, 12, 7, 5),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.78),
                  ],
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      att.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    sizeLabel,
                    style: TextStyle(
                      fontSize: 9,
                      color: Colors.white.withValues(alpha: 0.82),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFileTile(
    ColorScheme cs,
    bool isDark,
    bool exists,
    String sizeLabel,
  ) {
    final att = widget.attachment;
    final style = CopilotAttachmentVisualStyle.forFileName(
      att.fileName,
      cs,
      isDark: isDark,
    );
    final accent = exists ? style.color : cs.onSurfaceVariant;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      constraints: const BoxConstraints(maxWidth: 235),
      padding: const EdgeInsets.fromLTRB(8, 7, 10, 7),
      decoration: BoxDecoration(
        color: cs.surface.withValues(alpha: isDark ? 0.72 : 0.94),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _hovered
              ? accent.withValues(alpha: 0.8)
              : cs.outlineVariant.withValues(alpha: 0.65),
          width: _hovered ? 1.3 : 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: isDark ? 0.2 : 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              exists ? style.icon : Icons.file_present_outlined,
              size: 18,
              color: accent,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  att.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.4,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: isDark ? 0.22 : 0.14),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        style.badgeLabel,
                        style: TextStyle(
                          fontSize: 8.5,
                          fontWeight: FontWeight.w700,
                          color: accent,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      exists ? sizeLabel : 'No disponible',
                      style: TextStyle(
                        fontSize: 9.8,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (exists) ...[
            const SizedBox(width: 6),
            Icon(
              Icons.open_in_new_rounded,
              size: 13,
              color: _hovered
                  ? accent
                  : cs.onSurfaceVariant.withValues(alpha: 0.65),
            ),
          ],
        ],
      ),
    );
  }
}

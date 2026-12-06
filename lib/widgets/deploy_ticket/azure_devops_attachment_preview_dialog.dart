import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/azure_devops_models.dart';
import '../../services/azure_devops_service.dart';
import '../app_toast.dart';
import '../floating_window.dart';
import 'devops_markdown_view.dart';

/// Abre un visor modal flotante para previsualizar un archivo adjunto de un
/// Work Item de Azure DevOps (imágenes con zoom/pan, archivos de texto/código/
/// Markdown y apertura directa con la aplicación predeterminada para PDF u otros
/// binarios).
Future<void> showAzureDevOpsAttachmentPreviewDialog(
  BuildContext context, {
  required AzureDevOpsAttachmentSummary attachment,
}) {
  return showFloatingDialog<void>(
    context,
    (ctx, close) => _AzureDevOpsAttachmentPreviewDialog(
      attachment: attachment,
      onClose: () => close(),
    ),
    barrierDismissible: true,
  );
}

enum _AttachmentPreviewKind { image, markdown, text, binary }

_AttachmentPreviewKind _classifyAttachment(String fileName) {
  final lower = fileName.toLowerCase();
  final dot = lower.lastIndexOf('.');
  final ext = dot >= 0 ? lower.substring(dot + 1) : '';
  const imageExts = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};
  const textExts = {
    'txt',
    'sql',
    'pls',
    'pkb',
    'pks',
    'json',
    'xml',
    'yaml',
    'yml',
    'csv',
    'log',
    'cs',
    'dart',
    'js',
    'ts',
    'tsx',
    'jsx',
    'html',
    'htm',
    'css',
    'scss',
    'bat',
    'ps1',
    'sh',
    'ini',
    'cfg',
    'conf',
    'properties',
    'java',
    'py',
    'rb',
    'go',
    'rs',
    'c',
    'cpp',
    'h',
  };
  if (imageExts.contains(ext)) return _AttachmentPreviewKind.image;
  if (ext == 'md' || ext == 'markdown') return _AttachmentPreviewKind.markdown;
  if (textExts.contains(ext)) return _AttachmentPreviewKind.text;
  return _AttachmentPreviewKind.binary;
}

class _AzureDevOpsAttachmentPreviewDialog extends StatefulWidget {
  final AzureDevOpsAttachmentSummary attachment;
  final VoidCallback onClose;

  const _AzureDevOpsAttachmentPreviewDialog({
    required this.attachment,
    required this.onClose,
  });

  @override
  State<_AzureDevOpsAttachmentPreviewDialog> createState() =>
      _AzureDevOpsAttachmentPreviewDialogState();
}

class _AzureDevOpsAttachmentPreviewDialogState
    extends State<_AzureDevOpsAttachmentPreviewDialog> {
  final TransformationController _transformCtrl = TransformationController();

  bool _loading = true;
  bool _maximized = false;
  bool _openingExternal = false;
  bool _markdownRendered = true;
  String? _error;
  Uint8List? _bytes;
  String? _decodedText;

  _AttachmentPreviewKind get _kind =>
      _classifyAttachment(widget.attachment.fileName);

  @override
  void initState() {
    super.initState();
    _loadBytes();
  }

  @override
  void dispose() {
    _transformCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadBytes() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final bytes = await AzureDevOpsService.instance.downloadAttachment(
        widget.attachment.id,
        fileName: widget.attachment.fileName,
      );
      if (!mounted) return;
      String? decoded;
      if (_kind == _AttachmentPreviewKind.text ||
          _kind == _AttachmentPreviewKind.markdown) {
        try {
          decoded = utf8.decode(bytes);
        } catch (_) {
          decoded = latin1.decode(bytes, allowInvalid: true);
        }
      }
      setState(() {
        _bytes = bytes;
        _decodedText = decoded;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _saveAs() async {
    final bytes = _bytes;
    if (bytes == null) return;
    try {
      final targetPath = await FilePicker.saveFile(
        dialogTitle: 'Guardar adjunto',
        fileName: widget.attachment.fileName,
      );
      if (targetPath == null || targetPath.trim().isEmpty) return;
      await File(targetPath).writeAsBytes(bytes, flush: true);
      AppToast.success('Adjunto guardado en $targetPath');
    } catch (e) {
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _openWithSystemApp() async {
    final bytes = _bytes;
    if (bytes == null) return;
    setState(() => _openingExternal = true);
    try {
      final safeName = widget.attachment.fileName.replaceAll(
        RegExp(r'[<>:"/\\|?*]'),
        '_',
      );
      final dir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}sirweb_devops_preview',
      );
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final tempFile = File(
        '${dir.path}${Platform.pathSeparator}${widget.attachment.id}_$safeName',
      );
      await tempFile.writeAsBytes(bytes, flush: true);

      if (Platform.isWindows) {
        await Process.run('cmd', ['/c', 'start', '', tempFile.path]);
      } else {
        await launchUrl(
          Uri.file(tempFile.path),
          mode: LaunchMode.externalApplication,
        );
      }
    } catch (e) {
      AppToast.error(
        'No se pudo abrir externamente: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    } finally {
      if (mounted) setState(() => _openingExternal = false);
    }
  }

  String _formatBytes(int count) {
    if (count < 1024) return '$count B';
    if (count < 1024 * 1024) return '${(count / 1024).toStringAsFixed(1)} KB';
    return '${(count / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final screen = MediaQuery.sizeOf(context);

    final width = _maximized
        ? (screen.width - 24).clamp(480.0, double.infinity)
        : (screen.width * 0.72).clamp(520.0, 960.0);
    final height = _maximized
        ? (screen.height - 24).clamp(420.0, double.infinity)
        : (screen.height * 0.78).clamp(420.0, 740.0);

    final sizeLabel = _bytes != null
        ? _formatBytes(_bytes!.length)
        : (widget.attachment.size != null
              ? _formatBytes(widget.attachment.size!)
              : '');

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E1E22) : cs.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.65),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.55 : 0.2),
              blurRadius: 28,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Cabecera
            Container(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF26262B)
                    : const Color(0xFFF6F8FA),
                border: Border(
                  bottom: BorderSide(
                    color: cs.outlineVariant.withValues(
                      alpha: isDark ? 0.35 : 0.55,
                    ),
                  ),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.attachment_rounded, size: 18, color: cs.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.attachment.fileName,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (sizeLabel.isNotEmpty ||
                            (widget.attachment.comment?.isNotEmpty == true))
                          Text(
                            [
                              if (sizeLabel.isNotEmpty) sizeLabel,
                              if (widget.attachment.comment?.isNotEmpty == true)
                                widget.attachment.comment!,
                            ].join(' · '),
                            style: TextStyle(
                              fontSize: 11,
                              color: cs.onSurfaceVariant,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                  if (_kind == _AttachmentPreviewKind.markdown &&
                      _decodedText != null) ...[
                    SegmentedButton<bool>(
                      showSelectedIcon: false,
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      segments: const [
                        ButtonSegment(
                          value: true,
                          label: Text(
                            'Vista previa',
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                        ButtonSegment(
                          value: false,
                          label: Text('Código', style: TextStyle(fontSize: 11)),
                        ),
                      ],
                      selected: {_markdownRendered},
                      onSelectionChanged: (sel) =>
                          setState(() => _markdownRendered = sel.first),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (_decodedText != null)
                    IconButton(
                      tooltip: 'Copiar contenido',
                      iconSize: 17,
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: _decodedText!));
                        AppToast.success('Contenido copiado al portapapeles.');
                      },
                      icon: const Icon(Icons.copy_rounded),
                    ),
                  if (_kind == _AttachmentPreviewKind.image && _bytes != null)
                    IconButton(
                      tooltip: 'Restablecer zoom',
                      iconSize: 17,
                      visualDensity: VisualDensity.compact,
                      onPressed: () =>
                          _transformCtrl.value = Matrix4.identity(),
                      icon: const Icon(Icons.center_focus_strong_outlined),
                    ),
                  if (_bytes != null) ...[
                    IconButton(
                      tooltip: 'Abrir con aplicación del sistema',
                      iconSize: 17,
                      visualDensity: VisualDensity.compact,
                      onPressed: _openingExternal ? null : _openWithSystemApp,
                      icon: const Icon(Icons.open_in_new_rounded),
                    ),
                    IconButton(
                      tooltip: 'Guardar como...',
                      iconSize: 17,
                      visualDensity: VisualDensity.compact,
                      onPressed: _saveAs,
                      icon: const Icon(Icons.download_rounded),
                    ),
                  ],
                  IconButton(
                    tooltip: _maximized ? 'Restaurar tamaño' : 'Maximizar',
                    iconSize: 17,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _maximized = !_maximized),
                    icon: Icon(
                      _maximized
                          ? Icons.close_fullscreen_rounded
                          : Icons.open_in_full_rounded,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Cerrar',
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),

            // Contenido del visor
            Expanded(child: _buildBody(cs, isDark)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(ColorScheme cs, bool isDark) {
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(strokeWidth: 2.5),
            SizedBox(height: 12),
            Text('Cargando adjunto...', style: TextStyle(fontSize: 12.5)),
          ],
        ),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded, size: 36, color: cs.error),
              const SizedBox(height: 10),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: cs.onSurface),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _loadBytes,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Reintentar'),
              ),
            ],
          ),
        ),
      );
    }

    final bytes = _bytes;
    if (bytes == null) {
      return const Center(child: Text('Sin contenido para mostrar.'));
    }

    switch (_kind) {
      case _AttachmentPreviewKind.image:
        return Container(
          color: isDark ? const Color(0xFF131418) : const Color(0xFFF0F2F5),
          child: InteractiveViewer(
            transformationController: _transformCtrl,
            minScale: 0.25,
            maxScale: 6.0,
            child: Center(
              child: Image.memory(
                bytes,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => _buildBinaryFallback(cs, isDark),
              ),
            ),
          ),
        );

      case _AttachmentPreviewKind.markdown:
        final text = _decodedText ?? '';
        if (_markdownRendered) {
          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: DevOpsMarkdownView(data: text, fontSize: 13),
          );
        }
        return _buildMonospaceText(text, cs, isDark);

      case _AttachmentPreviewKind.text:
        return _buildMonospaceText(_decodedText ?? '', cs, isDark);

      case _AttachmentPreviewKind.binary:
        return _buildBinaryFallback(cs, isDark);
    }
  }

  Widget _buildMonospaceText(String text, ColorScheme cs, bool isDark) {
    return Container(
      color: isDark ? const Color(0xFF14161B) : cs.surfaceContainerLowest,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SelectableText(
            text.isEmpty ? '(Archivo vacío)' : text,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 12.2,
              height: 1.48,
              color: cs.onSurface,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBinaryFallback(ColorScheme cs, bool isDark) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          color: isDark
              ? cs.surfaceContainerLow.withValues(alpha: 0.7)
              : cs.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.5)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.insert_drive_file_outlined, size: 42, color: cs.primary),
            const SizedBox(height: 10),
            Text(
              widget.attachment.fileName,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Este formato no tiene vista previa integrada. Puedes abrirlo directamente con la aplicación predeterminada de Windows o guardarlo en disco.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: cs.onSurfaceVariant,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _openingExternal ? null : _openWithSystemApp,
                  icon: _openingExternal
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('Abrir con aplicación'),
                ),
                OutlinedButton.icon(
                  onPressed: _saveAs,
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: const Text('Guardar como...'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/azure_devops_models.dart';
import '../../services/azure_devops_service.dart';
import '../app_toast.dart';
import '../floating_window.dart';
import '../native_diff_viewer.dart';
import 'devops_markdown_view.dart';

/// Datos de comparación estilo Git para previsualizar cambios de un archivo
/// del pase frente a su versión actual en el ambiente destino.
class LocalFileDiffData {
  final String origText;
  final String modText;
  final String origLabel;
  final String modLabel;
  final bool isNewInTarget;
  final String? infoNote;

  const LocalFileDiffData({
    required this.origText,
    required this.modText,
    required this.origLabel,
    required this.modLabel,
    this.isNewInTarget = false,
    this.infoNote,
  });
}

/// Abre un visor modal flotante para previsualizar un archivo adjunto de un
/// Work Item de Azure DevOps (imágenes con zoom/pan, archivos de texto/código/
/// Markdown y apertura directa con la aplicación predeterminada para PDF u otros
/// binarios).
Future<void> showAzureDevOpsAttachmentPreviewDialog(
  BuildContext context, {
  required AzureDevOpsAttachmentSummary attachment,
  String? project,
}) {
  return showFloatingDialog<void>(
    context,
    (ctx, close) => _AzureDevOpsAttachmentPreviewDialog(
      attachment: attachment,
      project: project,
      onClose: () => close(),
    ),
    barrierDismissible: true,
  );
}

/// Abre el visor modal flotante para previsualizar rápidamente un archivo local
/// en disco (por ejemplo, un script generado en temporal antes de subirlo a
/// Azure DevOps).
///
/// Cuando [diffLoader] se proporciona, habilita el modo de comparación estilo
/// Git (lado a lado por defecto, con opción de cambiar a unificado y al
/// archivo completo).
Future<void> showLocalFilePreviewDialog(
  BuildContext context, {
  required String filePath,
  required String fileName,
  int? byteSize,
  String? subtitle,
  Future<LocalFileDiffData> Function()? diffLoader,
  String? diffLabel,
}) {
  return showFloatingDialog<void>(
    context,
    (ctx, close) => _AzureDevOpsAttachmentPreviewDialog(
      localFilePath: filePath,
      localFileName: fileName,
      localFileSize: byteSize,
      localSubtitle: subtitle,
      diffLoader: diffLoader,
      diffLabel: diffLabel,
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
  final AzureDevOpsAttachmentSummary? attachment;
  final String? project;
  final String? localFilePath;
  final String? localFileName;
  final int? localFileSize;
  final String? localSubtitle;
  final Future<LocalFileDiffData> Function()? diffLoader;
  final String? diffLabel;
  final VoidCallback onClose;

  const _AzureDevOpsAttachmentPreviewDialog({
    this.attachment,
    this.project,
    this.localFilePath,
    this.localFileName,
    this.localFileSize,
    this.localSubtitle,
    this.diffLoader,
    this.diffLabel,
    required this.onClose,
  }) : assert(attachment != null || localFilePath != null);

  String get displayFileName =>
      attachment?.fileName ?? localFileName ?? 'archivo';

  int? get initialByteSize => attachment?.size ?? localFileSize;

  String? get displaySubtitle => attachment?.comment ?? localSubtitle;

  bool get isLocalFile => localFilePath != null;

  bool get hasDiffSupport => diffLoader != null;

  @override
  State<_AzureDevOpsAttachmentPreviewDialog> createState() =>
      _AzureDevOpsAttachmentPreviewDialogState();
}

class _AzureDevOpsAttachmentPreviewDialogState
    extends State<_AzureDevOpsAttachmentPreviewDialog> {
  static const String _prefKeyDiffSideBySide =
      'deploy_ticket_diff_side_by_side';
  static const String _prefKeyDiffShowAllLines =
      'deploy_ticket_diff_show_all_lines';

  final TransformationController _transformCtrl = TransformationController();
  late final NativeDiffController _diffController;
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final FocusNode _dialogFocusNode = FocusNode();
  final ScrollController _textVerticalScrollCtrl = ScrollController();
  final ScrollController _textHorizontalScrollCtrl = ScrollController();

  bool _loading = true;
  bool _maximized = false;
  bool _openingExternal = false;
  bool _markdownRendered = true;
  String? _error;
  Uint8List? _bytes;
  String? _decodedText;

  // Estado de búsqueda dentro del texto / diff
  bool _searchVisible = false;
  String _searchQuery = '';
  List<_TextSearchMatch> _textMatches = const <_TextSearchMatch>[];
  List<_DiffSearchMatch> _diffMatches = const <_DiffSearchMatch>[];
  int _currentMatchIndex = -1;

  // Estado de vista de cambios estilo Git
  late bool _showDiffMode;
  bool _diffLoading = false;
  String? _diffError;
  LocalFileDiffData? _diffData;
  bool _diffSideBySide = true; // Lado a lado por defecto
  bool _diffShowAllLines = false;
  int _addedLines = 0;
  int _removedLines = 0;

  _AttachmentPreviewKind get _kind =>
      _classifyAttachment(widget.displayFileName);

  bool get _isDiffViewActive => widget.hasDiffSupport && _showDiffMode;

  bool get _canSearchCurrentView {
    if (_isDiffViewActive) return _diffData != null;
    return (_kind == _AttachmentPreviewKind.text ||
            _kind == _AttachmentPreviewKind.markdown) &&
        _decodedText != null;
  }

  int get _activeMatchCount =>
      _isDiffViewActive ? _diffMatches.length : _textMatches.length;

  @override
  void initState() {
    super.initState();
    _diffController = NativeDiffController();
    _diffController.addListener(_onDiffControllerChanged);
    _showDiffMode = widget.hasDiffSupport;
    _loadBytes();
    if (widget.hasDiffSupport) {
      unawaited(_loadDiffPreferences());
      _loadDiff();
    }
  }

  Future<void> _loadDiffPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedSideBySide = prefs.getBool(_prefKeyDiffSideBySide);
      final savedShowAll = prefs.getBool(_prefKeyDiffShowAllLines);
      if (!mounted) return;
      if (savedSideBySide != null || savedShowAll != null) {
        setState(() {
          if (savedSideBySide != null) _diffSideBySide = savedSideBySide;
          if (savedShowAll != null) _diffShowAllLines = savedShowAll;
        });
      }
    } catch (_) {}
  }

  Future<void> _saveDiffPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefKeyDiffSideBySide, _diffSideBySide);
      await prefs.setBool(_prefKeyDiffShowAllLines, _diffShowAllLines);
    } catch (_) {}
  }

  @override
  void dispose() {
    _diffController.removeListener(_onDiffControllerChanged);
    _diffController.dispose();
    _transformCtrl.dispose();
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    _dialogFocusNode.dispose();
    _textVerticalScrollCtrl.dispose();
    _textHorizontalScrollCtrl.dispose();
    super.dispose();
  }

  void _openSearchBar() {
    if (!_canSearchCurrentView) return;
    setState(() {
      _searchVisible = true;
      if (!_isDiffViewActive &&
          _kind == _AttachmentPreviewKind.markdown &&
          _markdownRendered) {
        _markdownRendered = false;
      }
      _recomputeMatches(keepIndex: true);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _searchFocusNode.requestFocus();
      if (_searchCtrl.text.isNotEmpty) {
        _searchCtrl.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _searchCtrl.text.length,
        );
      }
    });
  }

  void _closeSearchBar() {
    if (!_searchVisible) return;
    setState(() {
      _searchVisible = false;
      _searchQuery = '';
      _searchCtrl.clear();
      _textMatches = const <_TextSearchMatch>[];
      _diffMatches = const <_DiffSearchMatch>[];
      _currentMatchIndex = -1;
    });
  }

  void _onSearchChanged(String raw) {
    final trimmed = raw.trim();
    setState(() {
      _searchQuery = trimmed;
      if (trimmed.isNotEmpty &&
          !_isDiffViewActive &&
          _kind == _AttachmentPreviewKind.markdown &&
          _markdownRendered) {
        _markdownRendered = false;
      }
      _recomputeMatches(keepIndex: false);
    });
    if (_activeMatchCount > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToCurrentMatch();
      });
    }
  }

  void _recomputeMatches({required bool keepIndex}) {
    final query = _searchQuery.toLowerCase();
    if (query.isEmpty) {
      _textMatches = const <_TextSearchMatch>[];
      _diffMatches = const <_DiffSearchMatch>[];
      _currentMatchIndex = -1;
      return;
    }

    if (_isDiffViewActive) {
      final diff = _diffData;
      if (diff == null) {
        _diffMatches = const <_DiffSearchMatch>[];
        _currentMatchIndex = -1;
        return;
      }
      final results = <_DiffSearchMatch>[];
      final modLines = diff.modText.split('\n');
      for (var i = 0; i < modLines.length; i++) {
        final lowerLine = modLines[i].toLowerCase();
        var start = 0;
        while (true) {
          final idx = lowerLine.indexOf(query, start);
          if (idx < 0) break;
          results.add(_DiffSearchMatch(lineNum: i + 1, isModSide: true));
          start = idx + query.length;
        }
      }
      if (results.isEmpty) {
        final origLines = diff.origText.split('\n');
        for (var i = 0; i < origLines.length; i++) {
          final lowerLine = origLines[i].toLowerCase();
          var start = 0;
          while (true) {
            final idx = lowerLine.indexOf(query, start);
            if (idx < 0) break;
            results.add(_DiffSearchMatch(lineNum: i + 1, isModSide: false));
            start = idx + query.length;
          }
        }
      }
      _diffMatches = results;
      _textMatches = const <_TextSearchMatch>[];
    } else {
      final text = _decodedText ?? '';
      final lowerText = text.toLowerCase();
      final results = <_TextSearchMatch>[];
      var start = 0;
      var lineIndex = 0;
      var lastScanned = 0;
      while (true) {
        final idx = lowerText.indexOf(query, start);
        if (idx < 0) break;
        for (var i = lastScanned; i < idx; i++) {
          if (text.codeUnitAt(i) == 10) lineIndex++;
        }
        lastScanned = idx;
        results.add(
          _TextSearchMatch(
            start: idx,
            end: idx + query.length,
            lineIndex: lineIndex,
          ),
        );
        start = idx + query.length;
      }
      _textMatches = results;
      _diffMatches = const <_DiffSearchMatch>[];
    }

    final total = _activeMatchCount;
    if (total == 0) {
      _currentMatchIndex = -1;
    } else if (!keepIndex || _currentMatchIndex < 0) {
      _currentMatchIndex = 0;
    } else if (_currentMatchIndex >= total) {
      _currentMatchIndex = total - 1;
    }
  }

  void _stepMatch(int delta) {
    final total = _activeMatchCount;
    if (total == 0) return;
    setState(() {
      if (_currentMatchIndex < 0) {
        _currentMatchIndex = 0;
      } else {
        _currentMatchIndex = (_currentMatchIndex + delta) % total;
        if (_currentMatchIndex < 0) _currentMatchIndex += total;
      }
    });
    _scrollToCurrentMatch();
  }

  void _scrollToCurrentMatch() {
    if (_currentMatchIndex < 0) return;
    if (_isDiffViewActive) {
      if (_currentMatchIndex >= _diffMatches.length) return;
      final m = _diffMatches[_currentMatchIndex];
      if (m.isModSide) {
        _diffController.scrollToModLine(m.lineNum);
      } else {
        _diffController.scrollToOrigLine(m.lineNum);
      }
      return;
    }

    if (_currentMatchIndex >= _textMatches.length) return;
    if (!_textVerticalScrollCtrl.hasClients) return;
    final match = _textMatches[_currentMatchIndex];
    const lineHeightPx = 12.2 * 1.48;
    final viewport = _textVerticalScrollCtrl.position.viewportDimension;
    final target = (match.lineIndex * lineHeightPx - viewport * 0.35).clamp(
      0.0,
      _textVerticalScrollCtrl.position.maxScrollExtent,
    );
    _textVerticalScrollCtrl.animateTo(
      target,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
  }

  KeyEventResult _handleDialogKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isCtrlOrMeta =
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;

    if (isCtrlOrMeta && key == LogicalKeyboardKey.keyF) {
      if (_canSearchCurrentView) {
        _openSearchBar();
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.escape && _searchVisible) {
      _closeSearchBar();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f3 && _searchVisible) {
      _stepMatch(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onDiffControllerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadDiff() async {
    final loader = widget.diffLoader;
    if (loader == null) return;
    setState(() {
      _diffLoading = true;
      _diffError = null;
    });
    try {
      final data = await loader();
      if (!mounted) return;
      final hunks = computeHunks(data.origText, data.modText);
      var added = 0;
      var removed = 0;
      for (final h in hunks) {
        removed += (h.origEnd - h.origStart);
        added += (h.modEnd - h.modStart);
      }
      setState(() {
        _diffData = data;
        _addedLines = added;
        _removedLines = removed;
        _diffLoading = false;
        if (_searchVisible && _searchQuery.isNotEmpty) {
          _recomputeMatches(keepIndex: false);
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _diffLoading = false;
        _diffError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _loadBytes() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final Uint8List bytes;
      if (widget.isLocalFile) {
        final file = File(widget.localFilePath!);
        if (!file.existsSync()) {
          throw Exception(
            'El archivo temporal ya no está disponible en disco.',
          );
        }
        bytes = file.readAsBytesSync();
      } else {
        final att = widget.attachment!;
        bytes = await AzureDevOpsService.instance.downloadAttachment(
          project: widget.project,
          att.id,
          fileName: att.fileName,
        );
      }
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
        dialogTitle: widget.isLocalFile ? 'Guardar copia' : 'Guardar adjunto',
        fileName: widget.displayFileName,
      );
      if (targetPath == null || targetPath.trim().isEmpty) return;
      await File(targetPath).writeAsBytes(bytes, flush: true);
      AppToast.success('Archivo guardado en $targetPath');
    } catch (e) {
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _openWithSystemApp() async {
    final bytes = _bytes;
    if (bytes == null) return;
    setState(() => _openingExternal = true);
    try {
      String targetPath;
      if (widget.isLocalFile && await File(widget.localFilePath!).exists()) {
        targetPath = widget.localFilePath!;
      } else {
        final safeName = widget.displayFileName.replaceAll(
          RegExp(r'[<>:"/\\|?*]'),
          '_',
        );
        final dir = Directory(
          '${Directory.systemTemp.path}${Platform.pathSeparator}sirweb_devops_preview',
        );
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        final prefix =
            widget.attachment?.id ??
            DateTime.now().millisecondsSinceEpoch.toString();
        final tempFile = File(
          '${dir.path}${Platform.pathSeparator}${prefix}_$safeName',
        );
        await tempFile.writeAsBytes(bytes, flush: true);
        targetPath = tempFile.path;
      }

      if (Platform.isWindows) {
        await Process.run('cmd', ['/c', 'start', '', targetPath]);
      } else {
        await launchUrl(
          Uri.file(targetPath),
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
        : (widget.initialByteSize != null
              ? _formatBytes(widget.initialByteSize!)
              : '');

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(12),
      child: FocusScope(
        autofocus: true,
        onKeyEvent: _handleDialogKeyEvent,
        child: Focus(
          focusNode: _dialogFocusNode,
          autofocus: true,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            width: width,
            height: height,
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1E1E22) : cs.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: cs.outlineVariant.withValues(
                  alpha: isDark ? 0.45 : 0.65,
                ),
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
                      Icon(
                        Icons.attachment_rounded,
                        size: 18,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.displayFileName,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: cs.onSurface,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (sizeLabel.isNotEmpty ||
                                (widget.displaySubtitle?.isNotEmpty == true))
                              Text(
                                [
                                  if (sizeLabel.isNotEmpty) sizeLabel,
                                  if (widget.displaySubtitle?.isNotEmpty ==
                                      true)
                                    widget.displaySubtitle!,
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
                      if (widget.hasDiffSupport) ...[
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 320),
                          child: SegmentedButton<bool>(
                            showSelectedIcon: false,
                            style: ButtonStyle(
                              visualDensity: VisualDensity.compact,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: WidgetStateProperty.all(
                                const EdgeInsets.symmetric(horizontal: 8),
                              ),
                            ),
                            segments: [
                              ButtonSegment(
                                value: true,
                                icon: const Icon(
                                  Icons.difference_outlined,
                                  size: 14,
                                ),
                                label: Text(
                                  widget.diffLabel != null &&
                                          widget.diffLabel!.trim().isNotEmpty
                                      ? 'Cambios (${widget.diffLabel})'
                                      : 'Cambios',
                                  style: const TextStyle(fontSize: 11),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const ButtonSegment(
                                value: false,
                                icon: Icon(
                                  Icons.description_outlined,
                                  size: 14,
                                ),
                                label: Text(
                                  'Archivo',
                                  style: TextStyle(fontSize: 11),
                                ),
                              ),
                            ],
                            selected: {_showDiffMode},
                            onSelectionChanged: (sel) => setState(() {
                              _showDiffMode = sel.first;
                              if (_searchVisible) {
                                if (!_isDiffViewActive &&
                                    _kind == _AttachmentPreviewKind.markdown &&
                                    _markdownRendered &&
                                    _searchQuery.isNotEmpty) {
                                  _markdownRendered = false;
                                }
                                _recomputeMatches(keepIndex: false);
                              }
                            }),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                      if (!_showDiffMode &&
                          _kind == _AttachmentPreviewKind.markdown &&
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
                              label: Text(
                                'Código',
                                style: TextStyle(fontSize: 11),
                              ),
                            ),
                          ],
                          selected: {_markdownRendered},
                          onSelectionChanged: (sel) =>
                              setState(() => _markdownRendered = sel.first),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if (_canSearchCurrentView)
                        IconButton(
                          key: const ValueKey(
                            'attachment_preview_search_toggle',
                          ),
                          tooltip: _searchVisible
                              ? 'Ocultar búsqueda (Esc)'
                              : 'Buscar en el texto (Ctrl+F)',
                          iconSize: 17,
                          visualDensity: VisualDensity.compact,
                          color: _searchVisible ? cs.primary : null,
                          onPressed: () {
                            if (_searchVisible) {
                              _closeSearchBar();
                            } else {
                              _openSearchBar();
                            }
                          },
                          icon: const Icon(Icons.search_rounded),
                        ),
                      if (_decodedText != null)
                        IconButton(
                          tooltip: 'Copiar contenido',
                          iconSize: 17,
                          visualDensity: VisualDensity.compact,
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: _decodedText!),
                            );
                            AppToast.success(
                              'Contenido copiado al portapapeles.',
                            );
                          },
                          icon: const Icon(Icons.copy_rounded),
                        ),
                      if (_kind == _AttachmentPreviewKind.image &&
                          _bytes != null)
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
                          onPressed: _openingExternal
                              ? null
                              : _openWithSystemApp,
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
                        onPressed: () =>
                            setState(() => _maximized = !_maximized),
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

                // Barra de búsqueda colapsable (Ctrl+F o botón lupa)
                if (_searchVisible && _canSearchCurrentView)
                  _buildSearchBar(cs, isDark),

                // Contenido del visor
                Expanded(
                  child: widget.hasDiffSupport && _showDiffMode
                      ? _buildDiffBody(cs, isDark)
                      : _buildBody(cs, isDark),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSearchBar(ColorScheme cs, bool isDark) {
    final total = _activeMatchCount;
    final hasQuery = _searchQuery.isNotEmpty;
    final counterText = !hasQuery
        ? ''
        : total == 0
        ? 'Sin resultados'
        : '${_currentMatchIndex + 1} / $total';

    return Container(
      key: const ValueKey('attachment_preview_search_bar'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF202229) : cs.surfaceContainerLow,
        border: Border(
          bottom: BorderSide(
            color: cs.outlineVariant.withValues(alpha: isDark ? 0.4 : 0.6),
          ),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.search_rounded, size: 15, color: cs.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Focus(
              onKeyEvent: (_, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.enter) {
                  _stepMatch(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
                  return KeyEventResult.handled;
                }
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.escape) {
                  _closeSearchBar();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: TextField(
                key: const ValueKey('attachment_preview_search_field'),
                controller: _searchCtrl,
                focusNode: _searchFocusNode,
                onChanged: _onSearchChanged,
                style: TextStyle(fontSize: 12.2, color: cs.onSurface),
                decoration: InputDecoration(
                  hintText:
                      'Buscar en el texto… (Enter: siguiente, Esc: cerrar)',
                  hintStyle: TextStyle(
                    fontSize: 11.8,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(6),
                    borderSide: BorderSide(
                      color: cs.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(6),
                    borderSide: BorderSide(color: cs.primary, width: 1.2),
                  ),
                ),
              ),
            ),
          ),
          if (hasQuery) ...[
            const SizedBox(width: 8),
            Text(
              counterText,
              key: const ValueKey('attachment_preview_search_counter'),
              style: TextStyle(
                fontSize: 11.2,
                fontWeight: FontWeight.w600,
                color: total == 0 ? cs.error : cs.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(width: 4),
          IconButton(
            key: const ValueKey('attachment_preview_search_prev'),
            tooltip: 'Coincidencia anterior (Shift+Enter)',
            iconSize: 17,
            visualDensity: VisualDensity.compact,
            onPressed: total > 0 ? () => _stepMatch(-1) : null,
            icon: const Icon(Icons.keyboard_arrow_up_rounded),
          ),
          IconButton(
            key: const ValueKey('attachment_preview_search_next'),
            tooltip: 'Siguiente coincidencia (Enter)',
            iconSize: 17,
            visualDensity: VisualDensity.compact,
            onPressed: total > 0 ? () => _stepMatch(1) : null,
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
          ),
          IconButton(
            key: const ValueKey('attachment_preview_search_close'),
            tooltip: 'Cerrar búsqueda (Esc)',
            iconSize: 16,
            visualDensity: VisualDensity.compact,
            onPressed: _closeSearchBar,
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }

  Widget _buildDiffBody(ColorScheme cs, bool isDark) {
    if (_diffLoading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(strokeWidth: 2.5),
            const SizedBox(height: 12),
            Text(
              widget.diffLabel != null
                  ? 'Consultando cambios (${widget.diffLabel})...'
                  : 'Consultando versión destino para comparar...',
              style: const TextStyle(fontSize: 12.5),
            ),
          ],
        ),
      );
    }

    if (_diffError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline_rounded, size: 36, color: cs.error),
                const SizedBox(height: 10),
                Text(
                  'No se pudo comparar con el ambiente destino',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: cs.error,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 6),
                Text(
                  _diffError!,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: _loadDiff,
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('Reintentar'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => setState(() => _showDiffMode = false),
                      icon: const Icon(Icons.description_outlined, size: 16),
                      label: const Text('Ver archivo'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    final diff = _diffData;
    if (diff == null) {
      return const Center(child: Text('Sin datos de comparación.'));
    }

    final hasChanges = _addedLines > 0 || _removedLines > 0;
    final totalHunks = _diffController.totalHunks;
    final currentHunk = _diffController.currentHunk;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Sub-barra de controles estilo Git diff
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: isDark
                ? const Color(0xFF202228)
                : cs.surfaceContainerLow.withValues(alpha: 0.8),
            border: Border(
              bottom: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
          ),
          child: Wrap(
            spacing: 10,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // Badges de estado y resumen +/- líneas
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (diff.infoNote != null && diff.infoNote!.trim().isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.purple.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.purple.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.copy_all_outlined,
                            size: 13,
                            color: isDark
                                ? Colors.purpleAccent.shade100
                                : Colors.purple.shade700,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            diff.infoNote!,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: isDark
                                  ? Colors.purpleAccent.shade100
                                  : Colors.purple.shade800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (diff.isNewInTarget)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.green.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.green.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.fiber_new_rounded,
                            size: 14,
                            color: isDark
                                ? Colors.greenAccent
                                : Colors.green.shade800,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Objeto nuevo en ${diff.origLabel.split(' ').first}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: isDark
                                  ? Colors.greenAccent
                                  : Colors.green.shade800,
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (!hasChanges)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: cs.secondaryContainer.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'Sin diferencias respecto a ${diff.origLabel}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: cs.onSecondaryContainer,
                        ),
                      ),
                    ),
                  if (hasChanges) ...[
                    Text(
                      '+$_addedLines',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: isDark
                            ? Colors.greenAccent.shade400
                            : Colors.green.shade700,
                      ),
                    ),
                    Text(
                      '-$_removedLines',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: isDark
                            ? Colors.redAccent.shade200
                            : Colors.red.shade700,
                      ),
                    ),
                  ],
                ],
              ),

              // Controles de navegación y modo de diff
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (totalHunks > 0) ...[
                    Text(
                      '${currentHunk + 1}/$totalHunks',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Cambio anterior',
                      iconSize: 16,
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 26,
                        minHeight: 26,
                      ),
                      onPressed: () => _diffController.previousChange(),
                      icon: const Icon(Icons.keyboard_arrow_up_rounded),
                    ),
                    IconButton(
                      tooltip: 'Siguiente cambio',
                      iconSize: 16,
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 26,
                        minHeight: 26,
                      ),
                      onPressed: () => _diffController.nextChange(),
                      icon: const Icon(Icons.keyboard_arrow_down_rounded),
                    ),
                  ],
                  FilterChip(
                    label: Text(
                      _diffShowAllLines ? 'Todo' : 'Solo cambios',
                      style: const TextStyle(fontSize: 11),
                    ),
                    selected: _diffShowAllLines,
                    showCheckmark: false,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) {
                      setState(() => _diffShowAllLines = !_diffShowAllLines);
                      unawaited(_saveDiffPreferences());
                    },
                  ),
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
                          'Lado a lado',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                      ButtonSegment(
                        value: false,
                        label: Text(
                          'Unificado',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                    selected: {_diffSideBySide},
                    onSelectionChanged: (sel) {
                      setState(() => _diffSideBySide = sel.first);
                      unawaited(_saveDiffPreferences());
                    },
                  ),
                ],
              ),
            ],
          ),
        ),

        // Encabezado de columnas cuando está en modo Lado a lado
        if (_diffSideBySide)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: isDark
                  ? const Color(0xFF1A1C22)
                  : cs.surfaceContainerHighest.withValues(alpha: 0.45),
              border: Border(
                bottom: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Icon(
                        Icons.storage_rounded,
                        size: 13,
                        color: cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          diff.origLabel,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurfaceVariant,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Row(
                    children: [
                      Icon(
                        Icons.rocket_launch_outlined,
                        size: 13,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          diff.modLabel,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: cs.primary,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

        // Visor de diferencias nativo (estilo Git)
        Expanded(
          child: NativeDiffViewer(
            origText: diff.origText,
            modText: diff.modText,
            sideBySide: _diffSideBySide,
            showAllLines:
                _diffShowAllLines || diff.isNewInTarget || !hasChanges,
            searchQuery: _searchVisible ? _searchQuery : '',
            controller: _diffController,
          ),
        ),
      ],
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
                cacheWidth: 1600,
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
    final baseStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 12.2,
      height: 1.48,
      color: cs.onSurface,
    );

    Widget textWidget;
    if (text.isEmpty) {
      textWidget = SelectableText('(Archivo vacío)', style: baseStyle);
    } else if (_searchVisible &&
        _searchQuery.isNotEmpty &&
        _textMatches.isNotEmpty) {
      final spans = <TextSpan>[];
      var cursor = 0;
      for (var i = 0; i < _textMatches.length; i++) {
        final m = _textMatches[i];
        if (m.start > cursor) {
          spans.add(TextSpan(text: text.substring(cursor, m.start)));
        }
        final isActive = i == _currentMatchIndex;
        spans.add(
          TextSpan(
            text: text.substring(m.start, m.end),
            style: TextStyle(
              backgroundColor: isActive
                  ? const Color(0xFFFFB74D)
                  : (isDark
                        ? const Color(0xFF854D0E)
                        : const Color(0xFFFFF3B0)),
              color: isActive
                  ? const Color(0xFF1A1A1A)
                  : (isDark ? Colors.white : const Color(0xFF1A1A1A)),
              fontWeight: isActive ? FontWeight.w700 : null,
            ),
          ),
        );
        cursor = m.end;
      }
      if (cursor < text.length) {
        spans.add(TextSpan(text: text.substring(cursor)));
      }
      textWidget = SelectableText.rich(
        TextSpan(style: baseStyle, children: spans),
      );
    } else {
      textWidget = SelectableText(text, style: baseStyle);
    }

    return Container(
      color: isDark ? const Color(0xFF14161B) : cs.surfaceContainerLowest,
      child: SingleChildScrollView(
        controller: _textVerticalScrollCtrl,
        padding: const EdgeInsets.all(14),
        child: SingleChildScrollView(
          controller: _textHorizontalScrollCtrl,
          scrollDirection: Axis.horizontal,
          child: textWidget,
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
              widget.displayFileName,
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

class _TextSearchMatch {
  final int start;
  final int end;
  final int lineIndex;

  const _TextSearchMatch({
    required this.start,
    required this.end,
    required this.lineIndex,
  });
}

class _DiffSearchMatch {
  final int lineNum;
  final bool isModSide;

  const _DiffSearchMatch({required this.lineNum, required this.isModSide});
}

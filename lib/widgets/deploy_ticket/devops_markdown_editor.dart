import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/clipboard_image_service.dart';
import '../../services/devops_user_mention_service.dart';
import '../app_toast.dart';
import 'devops_markdown_view.dart';

typedef DevOpsImageUploader =
    Future<String?> Function(String fileName, Uint8List bytes);

/// Editor Markdown reutilizable para campos de contenido y comentarios de
/// Azure DevOps (Descripción, Criterios de Aceptación, Resolución,
/// Certificación, Comentarios, etc.).
///
/// - En modo **Vista previa** muestra el contenido completo renderizado con
///   [DevOpsMarkdownView] sin truncar.
/// - En modo **Escribir** ofrece una barra de herramientas Markdown (Negrita,
///   Cursiva, Encabezado, Código inline, Bloque de código, Lista, Lista
///   numerada, Cita, Enlace, Imagen), pegado de imágenes con `Ctrl+V` y
///   arrastre nativo (drag & drop) desde el Explorador de Windows cuando se
///   provee [onUploadImage].
class DevOpsMarkdownEditor extends StatefulWidget {
  final String title;
  final String? referenceName;
  final String? helperText;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hintText;
  final String emptyPreviewText;
  final IconData? icon;
  final bool startInPreviewWhenNotEmpty;
  final bool isModified;
  final int minLines;
  final int maxLines;
  final bool fillAvailableHeight;
  final bool showExpandToggle;
  final bool isExpanded;
  final VoidCallback? onToggleExpand;
  final VoidCallback? onChanged;
  final VoidCallback? onSubmitShortcut;
  final DevOpsImageUploader? onUploadImage;
  final DevOpsLocalImageResolver? localImageResolver;
  final List<DevOpsUserMention> mentionUsers;
  final bool enableMentions;
  final Key? textFieldKey;
  final Widget? footer;

  const DevOpsMarkdownEditor({
    super.key,
    required this.title,
    this.referenceName,
    this.helperText,
    required this.controller,
    this.focusNode,
    required this.hintText,
    this.emptyPreviewText =
        'Sin contenido. Haz clic en "Escribir" para agregar.',
    this.icon,
    this.startInPreviewWhenNotEmpty = true,
    this.isModified = false,
    this.minLines = 4,
    this.maxLines = 14,
    this.fillAvailableHeight = false,
    this.showExpandToggle = false,
    this.isExpanded = false,
    this.onToggleExpand,
    this.onChanged,
    this.onSubmitShortcut,
    this.onUploadImage,
    this.localImageResolver,
    this.mentionUsers = const <DevOpsUserMention>[],
    this.enableMentions = true,
    this.textFieldKey,
    this.footer,
  });

  @override
  State<DevOpsMarkdownEditor> createState() => _DevOpsMarkdownEditorState();
}

class _DevOpsMarkdownEditorState extends State<DevOpsMarkdownEditor> {
  static const _kImageExtensions = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};

  static const List<({String title, List<String> emojis})> _kEmojiCategories = [
    (
      title: 'Estado y revisión',
      emojis: [
        '✅',
        '❌',
        '⚠️',
        '🚫',
        '🔴',
        '🟡',
        '🟢',
        '🔵',
        '🚀',
        '🛠️',
        '🐛',
        '🔧',
        '🧪',
        '📦',
        '🔍',
        '📌',
      ],
    ),
    (
      title: 'Reacciones',
      emojis: [
        '👍',
        '👎',
        '👏',
        '🙌',
        '👌',
        '🤝',
        '💪',
        '🎉',
        '🔥',
        '⭐',
        '💡',
        '🙏',
        '👀',
        '💬',
        '🤔',
        '💯',
      ],
    ),
    (
      title: 'Caras',
      emojis: [
        '😀',
        '😊',
        '😄',
        '😅',
        '😉',
        '😎',
        '🤩',
        '🥳',
        '😐',
        '😕',
        '😟',
        '😢',
        '😤',
        '🤯',
        '😴',
        '🫡',
      ],
    ),
    (
      title: 'Trabajo y docs',
      emojis: [
        '📝',
        '📄',
        '📎',
        '📁',
        '🔗',
        '📊',
        '📈',
        '🕒',
        '📅',
        '🔒',
        '🔑',
        '💻',
        '🗄️',
        '⚡',
        '🎯',
        '🏁',
      ],
    ),
  ];

  FocusNode? _ownedFocusNode;
  final GlobalKey _emojiBtnKey = GlobalKey();
  OverlayEntry? _emojiOverlayEntry;
  final LayerLink _mentionLayerLink = LayerLink();
  final Object _mentionTapGroupId = Object();
  OverlayEntry? _mentionOverlayEntry;
  int _mentionHighlightIndex = 0;
  final Set<String> _insertedMentionTokens = <String>{};
  late _MentionHighlightTextController _displayController;
  bool _syncingControllers = false;
  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  late bool _previewMode;
  bool _focused = false;
  bool _draggingImage = false;
  bool _readingClipboard = false;
  bool _uploadingImage = false;
  String? _imageStatusLabel;

  bool get _isProcessingImage => _readingClipboard || _uploadingImage;

  List<String> _resolveMentionTokensForHighlight() {
    if (!widget.enableMentions) return const <String>[];
    return DevOpsUserMentionService.instance.knownMentionTokens(
      extraUsers: widget.mentionUsers,
      extraTokens: _insertedMentionTokens,
    );
  }

  @override
  void initState() {
    super.initState();
    _displayController = _MentionHighlightTextController(
      initialValue: widget.controller.value,
      mentionTokensProvider: _resolveMentionTokensForHighlight,
    );
    _displayController.addListener(_handleDisplayControllerChange);
    _previewMode =
        widget.startInPreviewWhenNotEmpty &&
        widget.controller.text.trim().isNotEmpty;
    _effectiveFocusNode.addListener(_handleFocusChange);
    widget.controller.addListener(_handleTextChange);
    if (widget.enableMentions) {
      unawaited(DevOpsUserMentionService.instance.ensureRecentLoaded());
    }
  }

  @override
  void didUpdateWidget(covariant DevOpsMarkdownEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleTextChange);
      widget.controller.addListener(_handleTextChange);
      _syncingControllers = true;
      _displayController.value = widget.controller.value;
      _syncingControllers = false;
    }
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownedFocusNode)?.removeListener(
        _handleFocusChange,
      );
      _effectiveFocusNode.addListener(_handleFocusChange);
    }
  }

  void _handleDisplayControllerChange() {
    if (_syncingControllers) return;
    if (widget.controller.value != _displayController.value) {
      _syncingControllers = true;
      widget.controller.value = _displayController.value;
      _syncingControllers = false;
    }
  }

  void _handleFocusChange() {
    if (!mounted) return;
    setState(() => _focused = _effectiveFocusNode.hasFocus);
    if (!_effectiveFocusNode.hasFocus) {
      _removeMentionOverlay();
    } else {
      _syncMentionOverlay();
    }
  }

  void _handleTextChange() {
    if (!mounted) return;
    if (!_syncingControllers &&
        _displayController.value != widget.controller.value) {
      _syncingControllers = true;
      _displayController.value = widget.controller.value;
      _syncingControllers = false;
    }
    setState(() {});
    if (_effectiveFocusNode.hasFocus && !_previewMode) {
      _syncMentionOverlay();
    }
  }

  @override
  void dispose() {
    _removeEmojiOverlay();
    _removeMentionOverlay();
    _effectiveFocusNode.removeListener(_handleFocusChange);
    _ownedFocusNode?.dispose();
    widget.controller.removeListener(_handleTextChange);
    _displayController.removeListener(_handleDisplayControllerChange);
    _displayController.dispose();
    super.dispose();
  }

  // ── Autocompletado de menciones @usuario ─────────────────────────────────

  ({int start, int end, String query})? _activeMentionSegment() {
    if (!widget.enableMentions || _previewMode) return null;
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    final cursor =
        sel.isValid && sel.baseOffset >= 0 && sel.baseOffset <= text.length
        ? sel.baseOffset
        : text.length;
    final beforeCursor = text.substring(0, cursor);
    final atIdx = beforeCursor.lastIndexOf('@');
    if (atIdx < 0) return null;

    // No disparar dentro de un correo electrónico (p. ej. user@dominio.com)
    if (atIdx > 0) {
      final prevChar = beforeCursor[atIdx - 1];
      if (!RegExp(r'[\s\(\[\{\>\,\;\:\-\/]').hasMatch(prevChar)) {
        return null;
      }
    }

    final query = beforeCursor.substring(atIdx + 1);
    if (query.contains('\n') ||
        query.contains('\r') ||
        query.length > 40 ||
        query.endsWith(' ') ||
        query.endsWith('\t')) {
      return null;
    }
    // Permitir hasta un espacio interno mientras se escribe nombre + apellido
    if (RegExp(r'\s{2,}').hasMatch(query)) return null;
    return (start: atIdx, end: cursor, query: query);
  }

  List<DevOpsUserMention> _currentMentionSuggestions(String query) {
    return DevOpsUserMentionService.instance.suggest(
      query,
      priorityUsers: widget.mentionUsers,
      limit: 8,
    );
  }

  void _removeMentionOverlay() {
    _mentionOverlayEntry?.remove();
    _mentionOverlayEntry = null;
    _mentionHighlightIndex = 0;
  }

  void _syncMentionOverlay() {
    if (!mounted || !widget.enableMentions || _previewMode) {
      _removeMentionOverlay();
      return;
    }
    final seg = _activeMentionSegment();
    if (seg == null) {
      _removeMentionOverlay();
      return;
    }
    final suggestions = _currentMentionSuggestions(seg.query);
    if (suggestions.isEmpty) {
      _removeMentionOverlay();
      return;
    }
    if (_mentionHighlightIndex >= suggestions.length) {
      _mentionHighlightIndex = 0;
    }
    if (_mentionOverlayEntry != null) {
      _mentionOverlayEntry!.markNeedsBuild();
      return;
    }

    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    _mentionOverlayEntry = OverlayEntry(
      builder: (overlayContext) {
        final activeSeg = _activeMentionSegment();
        if (activeSeg == null) return const SizedBox.shrink();
        final items = _currentMentionSuggestions(activeSeg.query);
        if (items.isEmpty) return const SizedBox.shrink();

        final cs = Theme.of(overlayContext).colorScheme;
        final isDark = Theme.of(overlayContext).brightness == Brightness.dark;
        final safeIdx = _mentionHighlightIndex.clamp(0, items.length - 1);

        return Positioned(
          width: 295,
          child: CompositedTransformFollower(
            link: _mentionLayerLink,
            showWhenUnlinked: false,
            targetAnchor: Alignment.bottomLeft,
            followerAnchor: Alignment.topLeft,
            offset: const Offset(10, 4),
            child: TextFieldTapRegion(
              child: TapRegion(
                groupId: _mentionTapGroupId,
                onTapOutside: (_) => _removeMentionOverlay(),
                child: Material(
                  key: const ValueKey('devops_md_mention_popover'),
                  elevation: 8,
                  color: isDark ? cs.surfaceContainerHigh : cs.surface,
                  borderRadius: BorderRadius.circular(10),
                  clipBehavior: Clip.antiAlias,
                  child: Container(
                    constraints: const BoxConstraints(maxHeight: 230),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.7),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 6, 10, 5),
                          child: Row(
                            children: [
                              Icon(
                                Icons.alternate_email_rounded,
                                size: 13,
                                color: cs.primary,
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  'Mencionar usuario (Enter o clic)',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Divider(
                          height: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.4),
                        ),
                        Flexible(
                          child: ListView.builder(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            shrinkWrap: true,
                            itemCount: items.length,
                            itemBuilder: (_, idx) {
                              final user = items[idx];
                              final highlighted = idx == safeIdx;
                              return InkWell(
                                key: ValueKey(
                                  'devops_md_mention_opt_${user.identityKey}',
                                ),
                                onTap: () => _applyMentionSuggestion(user),
                                onHover: (hovered) {
                                  if (hovered &&
                                      _mentionHighlightIndex != idx) {
                                    _mentionHighlightIndex = idx;
                                    WidgetsBinding.instance
                                        .addPostFrameCallback((_) {
                                          if (mounted) {
                                            _mentionOverlayEntry
                                                ?.markNeedsBuild();
                                          }
                                        });
                                  }
                                },
                                child: Container(
                                  color: highlighted
                                      ? cs.primary.withValues(
                                          alpha: isDark ? 0.18 : 0.10,
                                        )
                                      : Colors.transparent,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  child: Row(
                                    children: [
                                      CircleAvatar(
                                        radius: 11,
                                        backgroundColor: cs.primary.withValues(
                                          alpha: 0.16,
                                        ),
                                        child: Text(
                                          user.displayName.isNotEmpty
                                              ? user.displayName[0]
                                                    .toUpperCase()
                                              : '@',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: cs.primary,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Row(
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    user.displayName,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: cs.onSurface,
                                                    ),
                                                  ),
                                                ),
                                                if (user.roleHint != null &&
                                                    user
                                                        .roleHint!
                                                        .isNotEmpty) ...[
                                                  const SizedBox(width: 6),
                                                  Text(
                                                    user.roleHint!,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 9.8,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: cs.primary,
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                            if (user.email != null &&
                                                user.email != user.displayName)
                                              Text(
                                                user.email!,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 10.5,
                                                  color: cs.onSurfaceVariant,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
    overlay.insert(_mentionOverlayEntry!);
  }

  void _applyMentionSuggestion(DevOpsUserMention user) {
    final seg = _activeMentionSegment();
    final text = widget.controller.text;
    final insertion = '${user.insertText} ';
    final String updated;
    final int nextOffset;

    if (seg != null) {
      updated = text.replaceRange(seg.start, seg.end, insertion);
      nextOffset = seg.start + insertion.length;
    } else {
      final sel = widget.controller.selection;
      final start = sel.isValid && sel.start >= 0 ? sel.start : text.length;
      final end = sel.isValid && sel.end >= 0 ? sel.end : text.length;
      updated = text.replaceRange(start, end, insertion);
      nextOffset = start + insertion.length;
    }

    _insertedMentionTokens.add(user.insertText);
    _removeMentionOverlay();
    widget.controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
    widget.onChanged?.call();
    unawaited(DevOpsUserMentionService.instance.rememberMention(user));
    _effectiveFocusNode.requestFocus();
  }

  /// Inserta al final del comentario a las personas participantes del ticket
  /// (`widget.mentionUsers`) como referencias `@Nombre`, excluyendo al usuario
  /// autenticado actual cuando hay otros participantes y evitando duplicados.
  void _quickMentionTicketParticipants() {
    if (widget.mentionUsers.isEmpty) return;
    if (_previewMode) {
      _enterEditMode();
    }

    final others = widget.mentionUsers
        .where((u) => !DevOpsUserMentionService.isCurrentAuthUser(u))
        .toList();
    final candidates = others.isNotEmpty ? others : widget.mentionUsers;

    final currentText = widget.controller.text;
    final currentLower = currentText.toLowerCase();
    final toAppend = <String>[];
    final seen = <String>{};

    for (final user in candidates) {
      final token = user.insertText;
      final tokenLower = token.toLowerCase();
      if (!seen.add(tokenLower)) continue;
      if (currentLower.contains(tokenLower)) continue;
      toAppend.add(token);
      _insertedMentionTokens.add(token);
      unawaited(DevOpsUserMentionService.instance.rememberMention(user));
    }

    if (toAppend.isEmpty) {
      AppToast.info(
        'Todas las personas del ticket ya están mencionadas en el comentario.',
      );
      _effectiveFocusNode.requestFocus();
      return;
    }

    final suffix = '${toAppend.join(' ')} ';
    final trimmedEnd = currentText.trimRight();
    final updated = trimmedEnd.isEmpty ? suffix : '$trimmedEnd\n$suffix';

    _removeMentionOverlay();
    widget.controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: updated.length),
    );
    widget.onChanged?.call();
    _effectiveFocusNode.requestFocus();
  }

  void _triggerMentionFromToolbar() {
    if (_previewMode) {
      _enterEditMode();
    }
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    final start = sel.isValid && sel.start >= 0 ? sel.start : text.length;
    final end = sel.isValid && sel.end >= 0 ? sel.end : text.length;
    final needsSpace = start > 0 && !RegExp(r'\s').hasMatch(text[start - 1]);
    final prefix = needsSpace ? ' @' : '@';
    final updated = text.replaceRange(start, end, prefix);
    final nextOffset = start + prefix.length;
    widget.controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
    widget.onChanged?.call();
    _effectiveFocusNode.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncMentionOverlay();
    });
  }

  KeyEventResult _handleMentionKeyEvent(FocusNode node, KeyEvent event) {
    if (_mentionOverlayEntry == null || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final seg = _activeMentionSegment();
    final items = seg != null
        ? _currentMentionSuggestions(seg.query)
        : const <DevOpsUserMention>[];

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _removeMentionOverlay();
      return KeyEventResult.handled;
    }
    if (items.isEmpty) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _mentionHighlightIndex = (_mentionHighlightIndex + 1) % items.length;
      _mentionOverlayEntry?.markNeedsBuild();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _mentionHighlightIndex =
          (_mentionHighlightIndex - 1 + items.length) % items.length;
      _mentionOverlayEntry?.markNeedsBuild();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.tab) {
      final idx = _mentionHighlightIndex.clamp(0, items.length - 1);
      _applyMentionSuggestion(items[idx]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _enterEditMode() {
    setState(() => _previewMode = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _effectiveFocusNode.requestFocus();
    });
  }

  void _insertMarkdownSyntax(String prefix, [String suffix = '']) {
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    final start = sel.isValid && sel.start >= 0 ? sel.start : text.length;
    final end = sel.isValid && sel.end >= 0 ? sel.end : text.length;
    final selected = text.substring(start, end);
    final replacement = '$prefix$selected$suffix';
    final updated = text.replaceRange(start, end, replacement);
    widget.controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(
        offset: start + prefix.length + selected.length,
      ),
    );
    _effectiveFocusNode.requestFocus();
    widget.onChanged?.call();
  }

  void _insertTextAtCursor(String snippet) {
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    final start = sel.isValid && sel.start >= 0 ? sel.start : text.length;
    final end = sel.isValid && sel.end >= 0 ? sel.end : text.length;
    final updated = text.replaceRange(start, end, snippet);
    widget.controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + snippet.length),
    );
    _effectiveFocusNode.requestFocus();
    widget.onChanged?.call();
  }

  bool _isSupportedImageName(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0) return false;
    final ext = fileName.substring(dot + 1).toLowerCase();
    return _kImageExtensions.contains(ext);
  }

  Future<void> _uploadAndInsertImages(
    List<({String fileName, Uint8List bytes})> images,
  ) async {
    final uploader = widget.onUploadImage;
    if (uploader == null || images.isEmpty || _uploadingImage) return;

    if (_previewMode) {
      setState(() => _previewMode = false);
    }
    setState(() {
      _uploadingImage = true;
      _imageStatusLabel = images.length > 1
          ? 'Subiendo ${images.length} imágenes...'
          : 'Subiendo imagen...';
    });

    try {
      final insertedSnippets = <String>[];
      for (var i = 0; i < images.length; i++) {
        final img = images[i];
        if (img.bytes.isEmpty) continue;
        if (images.length > 1 && mounted) {
          setState(
            () => _imageStatusLabel =
                'Subiendo imagen ${i + 1} de ${images.length}...',
          );
        }
        final url = await uploader(img.fileName, img.bytes);
        if (url != null && url.trim().isNotEmpty) {
          insertedSnippets.add('![${img.fileName}](${url.trim()})');
        }
      }
      if (!mounted) return;
      if (insertedSnippets.isNotEmpty) {
        final needsLeadingBreak =
            widget.controller.text.isNotEmpty &&
            !widget.controller.text.endsWith('\n');
        final prefix = needsLeadingBreak ? '\n' : '';
        _insertTextAtCursor('$prefix${insertedSnippets.join('\n')}\n');
      }
    } finally {
      if (mounted) {
        setState(() {
          _uploadingImage = false;
          if (!_readingClipboard) {
            _imageStatusLabel = null;
          }
        });
      }
    }
  }

  Future<void> _pickAndInsertImage() async {
    if (widget.onUploadImage == null) {
      _insertMarkdownSyntax('![', '](https://)');
      return;
    }
    try {
      final result = await FilePicker.pickFiles(
        dialogTitle: 'Seleccionar imagen para insertar',
        type: FileType.custom,
        allowedExtensions: _kImageExtensions.toList(),
        allowMultiple: true,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;

      final payload = <({String fileName, Uint8List bytes})>[];
      for (final f in result.files) {
        Uint8List? bytes = f.bytes;
        if (bytes == null && f.path != null && f.path!.isNotEmpty) {
          bytes = await File(f.path!).readAsBytes();
        }
        if (bytes != null && bytes.isNotEmpty) {
          payload.add((fileName: f.name, bytes: bytes));
        }
      }
      if (payload.isNotEmpty) {
        await _uploadAndInsertImages(payload);
      }
    } catch (e) {
      AppToast.error(
        'No se pudo cargar la imagen: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    }
  }

  Future<void> _handlePasteShortcut() async {
    if (_isProcessingImage) {
      AppToast.info('Ya hay una imagen procesándose. Espera un momento...');
      return;
    }

    if (widget.onUploadImage != null) {
      // Si el portapapeles ya tiene texto plano, evitar demorar el pegado
      // esperando a PowerShell salvo que no haya texto.
      // Nota: algunos navegadores ponen imagen + URL/HTML; en esos casos
      // `Clipboard.getData(kTextPlain)` puede venir vacío cuando es una captura
      // de pantalla pura (Win+Shift+S / Snipping Tool / copiar imagen).
      setState(() {
        _readingClipboard = true;
        _imageStatusLabel = 'Leyendo imagen del portapapeles...';
      });
      ClipboardImagePayload? clipImg;
      try {
        clipImg = await ClipboardImageService.readImage();
      } finally {
        if (mounted) {
          setState(() {
            _readingClipboard = false;
            if (!_uploadingImage) {
              _imageStatusLabel = null;
            }
          });
        }
      }
      if (!mounted) return;
      if (clipImg != null && clipImg.bytes.isNotEmpty) {
        await _uploadAndInsertImages([
          (fileName: clipImg.fileName, bytes: clipImg.bytes),
        ]);
        return;
      }
    }
    // Si no hay imagen en el portapapeles, pegar texto plano normalmente.
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty && mounted) {
      _insertTextAtCursor(text);
    }
  }

  Future<void> _handleDropFiles(DropDoneDetails details) async {
    if (!mounted) return;
    setState(() => _draggingImage = false);
    if (widget.onUploadImage == null || details.files.isEmpty) return;

    final images = <({String fileName, Uint8List bytes})>[];
    int ignoredCount = 0;

    for (final xfile in details.files) {
      final name = xfile.name.isNotEmpty
          ? xfile.name
          : xfile.path.split(Platform.pathSeparator).last;
      if (!_isSupportedImageName(name)) {
        ignoredCount++;
        continue;
      }
      try {
        final bytes = await xfile.readAsBytes();
        if (bytes.isNotEmpty) {
          images.add((fileName: name, bytes: bytes));
        }
      } catch (_) {
        ignoredCount++;
      }
    }

    if (ignoredCount > 0 && images.isEmpty) {
      AppToast.warning(
        'Solo se pueden soltar imágenes (PNG, JPG, GIF, WEBP, BMP) en este editor.',
      );
      return;
    }
    if (ignoredCount > 0) {
      AppToast.info(
        'Se omitieron $ignoredCount archivo(s) que no son imágenes.',
      );
    }
    if (images.isNotEmpty) {
      await _uploadAndInsertImages(images);
    }
  }

  void _removeEmojiOverlay() {
    final entry = _emojiOverlayEntry;
    _emojiOverlayEntry = null;
    if (entry != null) {
      entry.remove();
      entry.dispose();
    }
  }

  void _toggleEmojiPicker() {
    if (_emojiOverlayEntry != null) {
      _removeEmojiOverlay();
      return;
    }
    Tooltip.dismissAllToolTips();

    final btnContext = _emojiBtnKey.currentContext;
    if (btnContext == null) return;
    final overlayState = Overlay.maybeOf(context, rootOverlay: true);
    final overlayBox = overlayState?.context.findRenderObject() as RenderBox?;
    final btnBox = btnContext.findRenderObject() as RenderBox?;
    if (overlayState == null || overlayBox == null || btnBox == null) return;

    final btnTopLeft = btnBox.localToGlobal(Offset.zero, ancestor: overlayBox);
    final overlaySize = overlayBox.size;
    const double popupWidth = 316;
    const double popupMaxHeight = 280;
    const double margin = 8;

    double left = btnTopLeft.dx;
    if (left + popupWidth > overlaySize.width - margin) {
      left = (overlaySize.width - popupWidth - margin).clamp(
        margin,
        double.infinity,
      );
    }

    final spaceBelow =
        overlaySize.height - (btnTopLeft.dy + btnBox.size.height) - margin;
    final showAbove =
        spaceBelow < popupMaxHeight && btnTopLeft.dy > popupMaxHeight;
    final top = showAbove
        ? (btnTopLeft.dy - popupMaxHeight - 4).clamp(margin, double.infinity)
        : (btnTopLeft.dy + btnBox.size.height + 4).clamp(
            margin,
            (overlaySize.height - popupMaxHeight - margin).clamp(
              margin,
              double.infinity,
            ),
          );

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final entry = OverlayEntry(
      builder: (_) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _removeEmojiOverlay,
              child: const SizedBox.expand(),
            ),
          ),
          Positioned(
            left: left,
            top: top,
            child: Material(
              elevation: 10,
              color: isDark ? const Color(0xFF1F222A) : cs.surface,
              surfaceTintColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(
                  color: cs.outlineVariant.withValues(
                    alpha: isDark ? 0.55 : 0.75,
                  ),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: popupWidth,
                  maxHeight: popupMaxHeight,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < _kEmojiCategories.length; i++) ...[
                        if (i > 0) const SizedBox(height: 8),
                        Text(
                          _kEmojiCategories[i].title,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 2,
                          runSpacing: 2,
                          children: _kEmojiCategories[i].emojis.map((emoji) {
                            return InkWell(
                              onTap: () {
                                _removeEmojiOverlay();
                                if (mounted) {
                                  _insertTextAtCursor(emoji);
                                }
                              },
                              borderRadius: BorderRadius.circular(6),
                              child: SizedBox(
                                width: 34,
                                height: 32,
                                child: Center(
                                  child: Text(
                                    emoji,
                                    style: const TextStyle(fontSize: 17),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    _emojiOverlayEntry = entry;
    overlayState.insert(entry);
  }

  Widget _buildEmojiPickerButton(BuildContext context, bool isDark) {
    return KeyedSubtree(
      key: _emojiBtnKey,
      child: _MarkdownToolbarBtn(
        icon: Icons.emoji_emotions_outlined,
        tooltip: 'Insertar emoji',
        onTap: _toggleEmojiPicker,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final hasText = widget.controller.text.trim().isNotEmpty;
    final acceptsImages = widget.onUploadImage != null;

    final borderColor = _draggingImage
        ? cs.primary
        : widget.isExpanded
        ? cs.primary.withValues(alpha: 0.78)
        : _focused
        ? cs.primary.withValues(alpha: 0.85)
        : widget.isModified
        ? cs.tertiary.withValues(alpha: 0.7)
        : cs.outlineVariant.withValues(alpha: isDark ? 0.42 : 0.65);

    Widget buildBody() {
      if (_previewMode) {
        final previewContent = InkWell(
          onDoubleTap: _enterEditMode,
          borderRadius: widget.footer == null
              ? const BorderRadius.vertical(bottom: Radius.circular(11))
              : BorderRadius.zero,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            child: hasText
                ? DevOpsMarkdownView(
                    data: widget.controller.text,
                    fontSize: 12.6,
                    lineHeight: 1.52,
                    localImageResolver: widget.localImageResolver,
                  )
                : Row(
                    children: [
                      Expanded(
                        child: Text(
                          widget.emptyPreviewText,
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _enterEditMode,
                        icon: const Icon(Icons.edit_outlined, size: 14),
                        label: const Text('Escribir'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ],
                  ),
          ),
        );
        return SingleChildScrollView(child: previewContent);
      }

      final shortcuts = <ShortcutActivator, VoidCallback>{
        if (widget.onSubmitShortcut != null)
          const SingleActivator(LogicalKeyboardKey.enter, control: true):
              widget.onSubmitShortcut!,
      };

      Widget editorField = TextField(
        key: widget.textFieldKey,
        controller: _displayController,
        focusNode: _effectiveFocusNode,
        minLines: widget.fillAvailableHeight ? null : widget.minLines,
        maxLines: widget.fillAvailableHeight ? null : widget.maxLines,
        expands: widget.fillAvailableHeight,
        textAlignVertical: widget.fillAvailableHeight
            ? TextAlignVertical.top
            : null,
        onChanged: (_) => widget.onChanged?.call(),
        style: const TextStyle(fontSize: 12.6, height: 1.5),
        decoration: InputDecoration(
          hintText: widget.hintText,
          hintStyle: TextStyle(
            fontSize: 12.2,
            color: cs.onSurfaceVariant.withValues(alpha: 0.65),
          ),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          isDense: true,
        ),
      );

      // Interceptar PasteTextIntent cubre Ctrl+V, Win+V (Ctrl+Meta+V en main.dart),
      // Shift+Insert y clic derecho -> Pegar sin disparos duplicados.
      if (acceptsImages) {
        editorField = Actions(
          actions: <Type, Action<Intent>>{
            PasteTextIntent: CallbackAction<PasteTextIntent>(
              onInvoke: (_) {
                _handlePasteShortcut();
                return null;
              },
            ),
          },
          child: editorField,
        );
      }

      if (shortcuts.isEmpty) {
        // continuar
      } else {
        editorField = CallbackShortcuts(
          bindings: shortcuts,
          child: editorField,
        );
      }

      if (widget.enableMentions) {
        editorField = Focus(
          skipTraversal: true,
          onKeyEvent: _handleMentionKeyEvent,
          child: CompositedTransformTarget(
            link: _mentionLayerLink,
            child: TapRegion(groupId: _mentionTapGroupId, child: editorField),
          ),
        );
      }
      return editorField;
    }

    final editorCard = AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerLow.withValues(alpha: 0.72)
            : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: borderColor,
          width: _draggingImage
              ? 2.0
              : ((_focused || widget.isExpanded) ? 1.5 : 1.0),
        ),
        boxShadow: _focused || _draggingImage || widget.isExpanded
            ? [
                BoxShadow(
                  color: cs.primary.withValues(
                    alpha: _draggingImage ? 0.18 : 0.10,
                  ),
                  blurRadius: _draggingImage ? 14 : 10,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: widget.fillAvailableHeight
                ? MainAxisSize.max
                : MainAxisSize.min,
            children: [
              if (widget.isExpanded)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: cs.primary.withValues(alpha: isDark ? 0.20 : 0.10),
                    border: Border(
                      bottom: BorderSide(
                        color: cs.primary.withValues(
                          alpha: isDark ? 0.38 : 0.28,
                        ),
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.open_in_full_rounded,
                        size: 13,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Vista expandida',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: cs.primary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '· Otras secciones ocultas temporalmente',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: cs.onSurfaceVariant,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (widget.onToggleExpand != null)
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            foregroundColor: cs.primary,
                          ),
                          onPressed: widget.onToggleExpand,
                          icon: const Icon(
                            Icons.close_fullscreen_rounded,
                            size: 13,
                          ),
                          label: const Text(
                            'Restaurar',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              // Cabecera: título + indicación opcional + pills Vista previa / Escribir + Maximizar
              Container(
                padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
                decoration: BoxDecoration(
                  color: isDark
                      ? cs.surfaceContainerHighest.withValues(alpha: 0.30)
                      : cs.surfaceContainerLow.withValues(alpha: 0.75),
                  border: Border(
                    bottom: BorderSide(
                      color: cs.outlineVariant.withValues(
                        alpha: isDark ? 0.30 : 0.45,
                      ),
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (widget.icon != null) ...[
                          Icon(widget.icon, size: 15, color: cs.primary),
                          const SizedBox(width: 6),
                        ],
                        Expanded(
                          child: Tooltip(
                            message: widget.referenceName ?? widget.title,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    widget.title,
                                    style: TextStyle(
                                      fontSize: 12.2,
                                      fontWeight: FontWeight.w700,
                                      color: cs.onSurface,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (widget.isModified) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: cs.tertiary.withValues(
                                        alpha: 0.16,
                                      ),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      'Modificado',
                                      style: TextStyle(
                                        fontSize: 9.8,
                                        fontWeight: FontWeight.w600,
                                        color: cs.tertiary,
                                      ),
                                    ),
                                  ),
                                ],
                                if (_isProcessingImage) ...[
                                  const SizedBox(width: 8),
                                  SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.8,
                                      color: cs.primary,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    _imageStatusLabel ?? 'Procesando imagen...',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: cs.primary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        _MarkdownModePill(
                          label: 'Vista previa',
                          icon: Icons.visibility_outlined,
                          selected: _previewMode,
                          onTap: () => setState(() => _previewMode = true),
                        ),
                        const SizedBox(width: 4),
                        _MarkdownModePill(
                          label: 'Escribir',
                          icon: Icons.edit_outlined,
                          selected: !_previewMode,
                          onTap: _enterEditMode,
                        ),
                        if (widget.showExpandToggle &&
                            widget.onToggleExpand != null) ...[
                          const SizedBox(width: 4),
                          IconButton(
                            tooltip: widget.isExpanded
                                ? 'Restaurar tamaño'
                                : 'Maximizar editor',
                            iconSize: 16,
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 28,
                            ),
                            padding: EdgeInsets.zero,
                            onPressed: widget.onToggleExpand,
                            icon: Icon(
                              widget.isExpanded
                                  ? Icons.close_fullscreen_rounded
                                  : Icons.open_in_full_rounded,
                              color: widget.isExpanded
                                  ? cs.primary
                                  : cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (widget.helperText != null &&
                        widget.helperText!.trim().isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 12,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.78),
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              widget.helperText!,
                              style: TextStyle(
                                fontSize: 10.8,
                                color: cs.onSurfaceVariant.withValues(
                                  alpha: 0.85,
                                ),
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              // Barra de herramientas Markdown en modo Escribir
              if (!_previewMode)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: isDark
                        ? cs.surfaceContainerHighest.withValues(alpha: 0.16)
                        : cs.surfaceContainerLow.withValues(alpha: 0.42),
                    border: Border(
                      bottom: BorderSide(
                        color: cs.outlineVariant.withValues(
                          alpha: isDark ? 0.22 : 0.35,
                        ),
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              _MarkdownToolbarBtn(
                                icon: Icons.title_rounded,
                                tooltip: 'Encabezado (## Título)',
                                onTap: () => _insertMarkdownSyntax('\n## '),
                              ),
                              _MarkdownToolbarBtn(
                                icon: Icons.format_bold_rounded,
                                tooltip: 'Negrita (**texto**)',
                                onTap: () => _insertMarkdownSyntax('**', '**'),
                              ),
                              _MarkdownToolbarBtn(
                                icon: Icons.format_italic_rounded,
                                tooltip: 'Cursiva (*texto*)',
                                onTap: () => _insertMarkdownSyntax('*', '*'),
                              ),
                              _MarkdownToolbarBtn(
                                icon: Icons.code_rounded,
                                tooltip: 'Código inline (`código`)',
                                onTap: () => _insertMarkdownSyntax('`', '`'),
                              ),
                              _MarkdownToolbarBtn(
                                icon: Icons.data_object_rounded,
                                tooltip: 'Bloque de código',
                                onTap: () => _insertMarkdownSyntax(
                                  '\n```sql\n',
                                  '\n```\n',
                                ),
                              ),
                              _MarkdownToolbarBtn(
                                icon: Icons.format_list_bulleted_rounded,
                                tooltip: 'Lista con viñetas (- ítem)',
                                onTap: () => _insertMarkdownSyntax('\n- '),
                              ),
                              _MarkdownToolbarBtn(
                                icon: Icons.format_list_numbered_rounded,
                                tooltip: 'Lista numerada (1. ítem)',
                                onTap: () => _insertMarkdownSyntax('\n1. '),
                              ),
                              _MarkdownToolbarBtn(
                                icon: Icons.format_quote_rounded,
                                tooltip: 'Cita (> texto)',
                                onTap: () => _insertMarkdownSyntax('\n> '),
                              ),
                              _MarkdownToolbarBtn(
                                icon: Icons.link_rounded,
                                tooltip: 'Enlace ([texto](url))',
                                onTap: () =>
                                    _insertMarkdownSyntax('[', '](https://)'),
                              ),
                              _MarkdownToolbarBtn(
                                icon: Icons.image_outlined,
                                tooltip: acceptsImages
                                    ? 'Insertar imagen (también puedes pegar con Ctrl+V o arrastrar)'
                                    : 'Imagen (![alt](url))',
                                onTap: _isProcessingImage
                                    ? null
                                    : _pickAndInsertImage,
                              ),
                              if (widget.enableMentions)
                                _MarkdownToolbarBtn(
                                  key: const ValueKey('devops_md_mention_btn'),
                                  icon: Icons.alternate_email_rounded,
                                  tooltip: 'Mencionar usuario (@usuario)',
                                  onTap: _triggerMentionFromToolbar,
                                ),
                              if (widget.enableMentions &&
                                  widget.mentionUsers.isNotEmpty)
                                _MarkdownToolbarBtn(
                                  key: const ValueKey(
                                    'devops_md_quick_mention_all_btn',
                                  ),
                                  icon: Icons.group_add_outlined,
                                  tooltip:
                                      'Mención rápida: agregar personas del ticket al final',
                                  onTap: _quickMentionTicketParticipants,
                                ),
                              _buildEmojiPickerButton(context, isDark),
                            ],
                          ),
                        ),
                      ),
                      if (acceptsImages)
                        Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: Text(
                            'Ctrl+V / Arrastrar imagen',
                            style: TextStyle(
                              fontSize: 10,
                              color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),

              // Indicador visible mientras se lee el portapapeles o se sube una imagen
              if (_isProcessingImage)
                Container(
                  key: const ValueKey('devops_md_image_progress'),
                  decoration: BoxDecoration(
                    color: cs.primary.withValues(alpha: isDark ? 0.16 : 0.08),
                    border: Border(
                      bottom: BorderSide(
                        color: cs.primary.withValues(alpha: 0.30),
                      ),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LinearProgressIndicator(
                        minHeight: 2.5,
                        color: cs.primary,
                        backgroundColor: cs.primary.withValues(alpha: 0.14),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: cs.primary,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _imageStatusLabel ?? 'Procesando imagen...',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.primary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

              // Cuerpo: Vista previa completa o editor Markdown
              if (widget.fillAvailableHeight)
                Expanded(child: buildBody())
              else
                Flexible(fit: FlexFit.loose, child: buildBody()),

              // Footer opcional (ej. botón Comentar + Notificar)
              if (widget.footer != null) widget.footer!,
            ],
          ),

          // Overlay visual al arrastrar imágenes sobre el editor
          if (_draggingImage)
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  color: cs.primary.withValues(alpha: isDark ? 0.22 : 0.12),
                  alignment: Alignment.center,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF1E2028) : cs.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: cs.primary, width: 1.5),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.add_photo_alternate_outlined,
                          size: 18,
                          color: cs.primary,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Suelta la imagen aquí para adjuntarla',
                          style: TextStyle(
                            fontSize: 12.2,
                            fontWeight: FontWeight.w700,
                            color: cs.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    if (!acceptsImages) return editorCard;

    return DropTarget(
      onDragEntered: (_) {
        if (mounted) setState(() => _draggingImage = true);
      },
      onDragExited: (_) {
        if (mounted) setState(() => _draggingImage = false);
      },
      onDragDone: _handleDropFiles,
      child: editorCard,
    );
  }
}

class _MarkdownModePill extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _MarkdownModePill({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(7),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? cs.primary.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: selected
                ? cs.primary.withValues(alpha: 0.45)
                : Colors.transparent,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13,
              color: selected ? cs.primary : cs.onSurfaceVariant,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? cs.primary : cs.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MarkdownToolbarBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  const _MarkdownToolbarBtn({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Icon(
            icon,
            size: 15,
            color: onTap == null
                ? cs.onSurfaceVariant.withValues(alpha: 0.4)
                : cs.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Controlador de texto interno que resalta las menciones `@usuario` dentro del
/// `TextField` con el mismo estilo azul de referencia de Azure DevOps.
class _MentionHighlightTextController extends TextEditingController {
  final List<String> Function() mentionTokensProvider;

  _MentionHighlightTextController({
    required TextEditingValue initialValue,
    required this.mentionTokensProvider,
  }) : super.fromValue(initialValue);

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final text = value.text;
    if (!text.contains('@')) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    final tokens = mentionTokensProvider();
    final regex = DevOpsUserMentionService.buildMentionHighlightRegex(tokens);
    final matches = regex.allMatches(text).toList();
    if (matches.isEmpty) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mentionStyle = (style ?? const TextStyle()).copyWith(
      color: isDark ? const Color(0xFF6CB8F6) : const Color(0xFF005A9E),
      fontWeight: FontWeight.w600,
      backgroundColor: isDark
          ? const Color(0xFF0078D4).withValues(alpha: 0.24)
          : const Color(0xFFE5F1FB),
    );

    final children = <InlineSpan>[];
    var last = 0;
    for (final m in matches) {
      if (m.start > last) {
        children.add(
          TextSpan(text: text.substring(last, m.start), style: style),
        );
      }
      children.add(
        TextSpan(text: text.substring(m.start, m.end), style: mentionStyle),
      );
      last = m.end;
    }
    if (last < text.length) {
      children.add(TextSpan(text: text.substring(last), style: style));
    }

    return TextSpan(style: style, children: children);
  }
}

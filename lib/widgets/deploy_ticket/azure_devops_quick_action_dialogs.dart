import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/azure_devops_models.dart';
import '../../models/mesa_ayuda_closure_info.dart';
import '../../services/azure_devops_service.dart';
import '../../services/devops_user_mention_service.dart';
import '../app_toast.dart';
import '../constellation_background.dart';
import '../floating_window.dart'
    show
        FloatingWindowSlots,
        MinimizedWindowCard,
        WindowGripPainter,
        showFloatingDialog,
        showFloatingWindowResult;
import 'azure_devops_auth_dialog.dart';
import 'devops_markdown_editor.dart';
import 'devops_markdown_view.dart';
import 'devops_mention_utils.dart';
import 'mesa_ayuda_closure_dialog.dart';

/// Abre una ventana flotante rápida para cambiar el estado de un Work Item de
/// Azure DevOps directamente desde la consulta de fichas de pase.
Future<AzureDevOpsWorkItemSummary?> showAzureDevOpsStateChangeDialog(
  BuildContext context, {
  required int workItemId,
  String? ticketDespliegueId,
  String? project,
  String? initialState,
  String? workItemTitle,
  String? workItemType,
  List<String> knownStates = const [],
  VoidCallback? onMutated,
}) {
  return showFloatingWindowResult<AzureDevOpsWorkItemSummary>(
    context,
    (ctx, close) => _AzureDevOpsStateChangeDialog(
      workItemId: workItemId,
      ticketDespliegueId: ticketDespliegueId,
      project: project,
      initialState: initialState,
      workItemTitle: workItemTitle,
      workItemType: workItemType,
      knownStates: knownStates,
      onMutated: onMutated,
      onClose: close,
    ),
  );
}

/// Abre una ventana flotante rápida para editar la caja de comentarios/contenido
/// de **Certificación** de un Work Item de Azure DevOps desde la consulta.
Future<AzureDevOpsWorkItemSummary?> showAzureDevOpsCertificationDialog(
  BuildContext context, {
  required int workItemId,
  String? ticketDespliegueId,
  String? project,
  String? workItemTitle,
  String? workItemType,
  VoidCallback? onMutated,
}) {
  return showFloatingWindowResult<AzureDevOpsWorkItemSummary>(
    context,
    (ctx, close) => _AzureDevOpsCertificationDialog(
      workItemId: workItemId,
      ticketDespliegueId: ticketDespliegueId,
      project: project,
      workItemTitle: workItemTitle,
      workItemType: workItemType,
      onMutated: onMutated,
      onClose: close,
    ),
  );
}

/// Abre una ventana flotante tipo chat para consultar el **Histórico de
/// comentarios** y enviar nuevos comentarios a un Work Item de Azure DevOps.
Future<bool?> showAzureDevOpsCommentsDialog(
  BuildContext context, {
  required int workItemId,
  String? ticketDespliegueId,
  String? workItemTitle,
  String? workItemType,
  int initialTabIndex = 0,
  VoidCallback? onMutated,
}) {
  return showFloatingWindowResult<bool>(
    context,
    (ctx, close) => _AzureDevOpsCommentsDialog(
      workItemId: workItemId,
      ticketDespliegueId: ticketDespliegueId,
      workItemTitle: workItemTitle,
      workItemType: workItemType,
      initialTabIndex: initialTabIndex,
      onMutated: onMutated,
      onClose: close,
    ),
  );
}

// =============================================================================
// SHELL FLOTANTE REUTILIZABLE (MOVER, REDIMENSIONAR, MINIMIZAR, MAXIMIZAR)
// =============================================================================

class QuickActionFloatingWindowShell extends StatefulWidget {
  final String title;
  final String? subtitle;
  final String minimizedTitle;
  final String? minimizedBadge;
  final IconData icon;
  final Color accentColor;
  final double initialWidth;
  final double initialHeight;
  final double minWidth;
  final double minHeight;
  final bool canClose;
  final VoidCallback onClose;
  final List<Widget> headerExtraActions;
  final Widget child;

  const QuickActionFloatingWindowShell({
    super.key,
    required this.title,
    this.subtitle,
    required this.minimizedTitle,
    this.minimizedBadge,
    required this.icon,
    required this.accentColor,
    required this.initialWidth,
    required this.initialHeight,
    this.minWidth = 480,
    this.minHeight = 360,
    this.canClose = true,
    required this.onClose,
    this.headerExtraActions = const [],
    required this.child,
  });

  @override
  State<QuickActionFloatingWindowShell> createState() =>
      _QuickActionFloatingWindowShellState();
}

class _QuickActionFloatingWindowShellState
    extends State<QuickActionFloatingWindowShell> {
  double _width = 640;
  double _height = 540;
  Offset _offset = Offset.zero;
  bool _positioned = false;
  bool _maximized = false;
  bool _minimized = false;
  bool _isDragging = false;
  bool _isResizing = false;
  Offset? _savedOffset;
  Size? _savedSize;
  int? _slot;

  @override
  void initState() {
    super.initState();
    _width = widget.initialWidth;
    _height = widget.initialHeight;
  }

  @override
  void dispose() {
    FloatingWindowSlots.release(_slot);
    super.dispose();
  }

  void _ensureInitialPosition(Size screen) {
    if (_positioned) return;
    _positioned = true;
    final clampedW = _width.clamp(
      widget.minWidth,
      (screen.width - 32).clamp(widget.minWidth, double.infinity),
    );
    final clampedH = _height.clamp(
      widget.minHeight,
      (screen.height - 48).clamp(widget.minHeight, double.infinity),
    );
    _width = clampedW;
    _height = clampedH;
    _offset = Offset(
      ((screen.width - _width) / 2).clamp(8.0, double.infinity),
      ((screen.height - _height) / 2).clamp(8.0, double.infinity),
    );
  }

  void _toggleMaximized() {
    setState(() {
      if (_minimized) {
        FloatingWindowSlots.release(_slot);
        _slot = null;
        _minimized = false;
      }
      if (_maximized) {
        if (_savedOffset != null) _offset = _savedOffset!;
        if (_savedSize != null) {
          _width = _savedSize!.width;
          _height = _savedSize!.height;
        }
        _maximized = false;
      } else {
        _savedOffset = _offset;
        _savedSize = Size(_width, _height);
        _maximized = true;
      }
    });
  }

  void _toggleMinimized() {
    setState(() {
      if (_minimized) {
        FloatingWindowSlots.release(_slot);
        _slot = null;
        _minimized = false;
      } else {
        _slot = FloatingWindowSlots.take();
        _minimized = true;
      }
    });
  }

  void _handleEscape() {
    if (_minimized) {
      _toggleMinimized();
      return;
    }
    if (widget.canClose) {
      widget.onClose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.of(context).size;
    _ensureInitialPosition(screen);

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    double left = _offset.dx;
    double top = _offset.dy;
    double w = _width;
    double h = _height;

    if (_minimized) {
      w = FloatingWindowSlots.barW;
      h = FloatingWindowSlots.barH;
      final (l, t) = FloatingWindowSlots.offsetFor(_slot ?? 0, screen);
      left = l;
      top = t;
    } else if (_maximized) {
      left = 12;
      top = 12;
      w = (screen.width - 24).clamp(widget.minWidth, double.infinity);
      h = (screen.height - 24).clamp(widget.minHeight, double.infinity);
    } else {
      final maxW = (screen.width - 24).clamp(widget.minWidth, double.infinity);
      final maxH = (screen.height - 24).clamp(
        widget.minHeight,
        double.infinity,
      );
      w = w.clamp(widget.minWidth, maxW);
      h = h.clamp(widget.minHeight, maxH);
      left = left.clamp(
        8.0,
        (screen.width - w - 8).clamp(8.0, double.infinity),
      );
      top = top.clamp(8.0, (screen.height - h - 8).clamp(8.0, double.infinity));
    }

    final radius = _maximized ? 10.0 : (_minimized ? 8.0 : 16.0);
    final animDuration = (_isDragging || _isResizing)
        ? Duration.zero
        : const Duration(milliseconds: 210);

    if (_minimized) {
      return Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            width: w,
            height: h,
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
              },
              child: Material(
                color: Colors.transparent,
                child: MinimizedWindowCard(
                  title: widget.minimizedTitle,
                  icon: widget.icon,
                  accentColor: widget.accentColor,
                  badge: widget.minimizedBadge,
                  badgeColor: widget.accentColor,
                  onRestore: _toggleMinimized,
                  onClose: widget.canClose ? widget.onClose : () {},
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Stack(
      children: [
        AnimatedPositioned(
          duration: animDuration,
          curve: Curves.easeOutCubic,
          left: left,
          top: top,
          width: w,
          height: h,
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): _handleEscape,
              const SingleActivator(LogicalKeyboardKey.f11): _toggleMaximized,
            },
            child: Focus(
              autofocus: true,
              child: Material(
                color: Colors.transparent,
                child: AnimatedContainer(
                  duration: animDuration,
                  curve: Curves.easeOutCubic,
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF1E1E22) : cs.surface,
                    borderRadius: BorderRadius.circular(radius),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(
                        alpha: isDark ? 0.35 : 0.6,
                      ),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.50 : 0.16,
                        ),
                        blurRadius: _maximized ? 18 : 28,
                        offset: Offset(0, _maximized ? 6 : 10),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ConstellationHeader(
                            width: double.infinity,
                            padding: const EdgeInsets.fromLTRB(18, 10, 10, 10),
                            onDark: true,
                            borderRadius: BorderRadius.only(
                              topLeft: Radius.circular(radius),
                              topRight: Radius.circular(radius),
                            ),
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  cs.primary,
                                  Color.lerp(
                                    cs.primary,
                                    isDark
                                        ? Colors.black
                                        : const Color(0xFF003D73),
                                    0.38,
                                  )!,
                                ],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onDoubleTap: _toggleMaximized,
                                    onPanStart: (_) {
                                      if (!_maximized) {
                                        setState(() => _isDragging = true);
                                      }
                                    },
                                    onPanUpdate: (details) {
                                      if (_maximized) return;
                                      setState(() {
                                        _offset = Offset(
                                          (_offset.dx + details.delta.dx).clamp(
                                            8.0,
                                            (screen.width - _width - 8).clamp(
                                              8.0,
                                              double.infinity,
                                            ),
                                          ),
                                          (_offset.dy + details.delta.dy).clamp(
                                            8.0,
                                            (screen.height - 64).clamp(
                                              8.0,
                                              double.infinity,
                                            ),
                                          ),
                                        );
                                      });
                                    },
                                    onPanEnd: (_) {
                                      if (_isDragging) {
                                        setState(() => _isDragging = false);
                                      }
                                    },
                                    child: MouseRegion(
                                      cursor: _maximized
                                          ? SystemMouseCursors.basic
                                          : (_isDragging
                                                ? SystemMouseCursors.grabbing
                                                : SystemMouseCursors.grab),
                                      child: Row(
                                        children: [
                                          Container(
                                            width: 34,
                                            height: 34,
                                            decoration: BoxDecoration(
                                              color: Colors.white.withValues(
                                                alpha: 0.18,
                                              ),
                                              shape: BoxShape.circle,
                                              border: Border.all(
                                                color: Colors.white.withValues(
                                                  alpha: 0.35,
                                                ),
                                                width: 1.5,
                                              ),
                                            ),
                                            child: Icon(
                                              widget.icon,
                                              size: 18,
                                              color: Colors.white,
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  widget.title,
                                                  style: const TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 15,
                                                    fontWeight: FontWeight.w700,
                                                    letterSpacing: 0.2,
                                                  ),
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                                if (widget.subtitle != null &&
                                                    widget.subtitle!
                                                        .trim()
                                                        .isNotEmpty)
                                                  Text(
                                                    widget.subtitle!,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      color: Colors.white
                                                          .withValues(
                                                            alpha: 0.86,
                                                          ),
                                                      fontSize: 11.5,
                                                      height: 1.25,
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                ...widget.headerExtraActions,
                                const SizedBox(width: 4),
                                _HeaderWindowControlButton(
                                  icon: Icons.remove_rounded,
                                  tooltip: 'Minimizar',
                                  onTap: _toggleMinimized,
                                ),
                                const SizedBox(width: 2),
                                _HeaderWindowControlButton(
                                  icon: _maximized
                                      ? Icons.fullscreen_exit_rounded
                                      : Icons.fullscreen_rounded,
                                  tooltip: _maximized
                                      ? 'Restaurar (F11)'
                                      : 'Maximizar (F11)',
                                  onTap: _toggleMaximized,
                                ),
                                const SizedBox(width: 2),
                                _HeaderWindowControlButton(
                                  icon: Icons.close_rounded,
                                  tooltip: 'Cerrar (Esc)',
                                  isClose: true,
                                  onTap: widget.canClose
                                      ? widget.onClose
                                      : null,
                                ),
                              ],
                            ),
                          ),
                          Expanded(child: widget.child),
                        ],
                      ),
                      if (!_maximized)
                        Positioned(
                          right: 2,
                          bottom: 2,
                          child: MouseRegion(
                            cursor: SystemMouseCursors.resizeUpLeftDownRight,
                            child: GestureDetector(
                              onPanStart: (_) =>
                                  setState(() => _isResizing = true),
                              onPanUpdate: (details) {
                                setState(() {
                                  final maxW = (screen.width - _offset.dx - 8)
                                      .clamp(widget.minWidth, double.infinity);
                                  final maxH = (screen.height - _offset.dy - 8)
                                      .clamp(widget.minHeight, double.infinity);
                                  _width = (_width + details.delta.dx).clamp(
                                    widget.minWidth,
                                    maxW,
                                  );
                                  _height = (_height + details.delta.dy).clamp(
                                    widget.minHeight,
                                    maxH,
                                  );
                                });
                              },
                              onPanEnd: (_) =>
                                  setState(() => _isResizing = false),
                              child: SizedBox(
                                width: 16,
                                height: 16,
                                child: CustomPaint(
                                  painter: WindowGripPainter(
                                    cs.onSurfaceVariant.withValues(alpha: 0.45),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _HeaderWindowControlButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool isClose;

  const _HeaderWindowControlButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.isClose = false,
  });

  @override
  State<_HeaderWindowControlButton> createState() =>
      _HeaderWindowControlButtonState();
}

class _HeaderWindowControlButtonState
    extends State<_HeaderWindowControlButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final hoverBg = widget.isClose
        ? const Color(0xFFE81123)
        : Colors.white.withValues(alpha: 0.18);
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 350),
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) {
          if (enabled) setState(() => _hovered = true);
        },
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hovered && enabled ? hoverBg : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(
              widget.icon,
              size: 16,
              color: !enabled
                  ? Colors.white38
                  : (_hovered
                        ? Colors.white
                        : Colors.white.withValues(alpha: 0.85)),
            ),
          ),
        ),
      ),
    );
  }
}

Color? _parseQuickHexColor(String? hex) {
  if (hex == null || hex.trim().isEmpty) return null;
  var clean = hex.trim().replaceFirst('#', '');
  if (clean.length == 6) clean = 'FF$clean';
  if (clean.length != 8) return null;
  final value = int.tryParse(clean, radix: 16);
  if (value == null) return null;
  return Color(value);
}

Color _quickStateAccentColor(String state, ColorScheme cs) {
  final s = state.trim().toLowerCase();
  if (s.contains('cerrad') ||
      s.contains('closed') ||
      s.contains('hecho') ||
      s.contains('done') ||
      s.contains('resuelt') ||
      s.contains('certific') ||
      s.contains('aprobad')) {
    return Colors.green;
  }
  if (s.contains('curso') ||
      s.contains('activ') ||
      s.contains('progres') ||
      s.contains('prueba') ||
      s.contains('qa') ||
      s.contains('testing')) {
    return Colors.blue;
  }
  if (s.contains('bloq') || s.contains('reject') || s.contains('cancel')) {
    return Colors.red;
  }
  if (s.contains('pend') || s.contains('nuevo') || s.contains('new')) {
    return Colors.orange;
  }
  return cs.primary;
}

Future<String?> _uploadQuickInlineImage({
  required BuildContext context,
  required int workItemId,
  required String fileName,
  required Uint8List bytes,
  String? project,
}) async {
  try {
    final att = await AzureDevOpsService.instance.uploadInlineAttachment(
      fileName: fileName,
      bytes: bytes,
      project: project,
      workItemId: workItemId,
    );
    if (att.url.trim().isEmpty) {
      AppToast.warning(
        'La imagen "$fileName" se subió pero Azure DevOps no devolvió su URL.',
      );
      return null;
    }
    AppToast.success('Imagen "$fileName" subida e insertada.');
    return att.url;
  } on AzureDevOpsApiException catch (e) {
    if (e.isAuthError && context.mounted) {
      final renewed = await AzureDevOpsAuthDialog.show(
        context,
        renewalReason: e.message,
      );
      if (renewed && context.mounted) {
        return _uploadQuickInlineImage(
          context: context,
          workItemId: workItemId,
          fileName: fileName,
          bytes: bytes,
          project: project,
        );
      }
      return null;
    }
    AppToast.error(e.message);
    return null;
  } catch (e) {
    AppToast.error(
      'No se pudo subir la imagen "$fileName": ${e.toString().replaceFirst('Exception: ', '')}',
    );
    return null;
  }
}

// =============================================================================
// 1. DIÁLOGO RÁPIDO: CAMBIO DE ESTADO DEL WORK ITEM
// =============================================================================

class _AzureDevOpsStateChangeDialog extends StatefulWidget {
  final int workItemId;
  final String? ticketDespliegueId;
  final String? project;
  final String? initialState;
  final String? workItemTitle;
  final String? workItemType;
  final List<String> knownStates;
  final VoidCallback? onMutated;
  final void Function([AzureDevOpsWorkItemSummary? result]) onClose;

  const _AzureDevOpsStateChangeDialog({
    required this.workItemId,
    this.ticketDespliegueId,
    this.project,
    this.initialState,
    this.workItemTitle,
    this.workItemType,
    this.knownStates = const [],
    this.onMutated,
    required this.onClose,
  });

  @override
  State<_AzureDevOpsStateChangeDialog> createState() =>
      _AzureDevOpsStateChangeDialogState();
}

class _AzureDevOpsStateChangeDialogState
    extends State<_AzureDevOpsStateChangeDialog> {
  final TextEditingController _estadoCtrl = TextEditingController();
  final TextEditingController _motivoCtrl = TextEditingController();
  final TextEditingController _comentarioCtrl = TextEditingController();
  final DevOpsMentionTracker _mentionTracker = DevOpsMentionTracker();

  List<AzureDevOpsIdentity> get _localMentionSuggestions =>
      buildLocalMentionsFromWorkItem(
        summary: _detail?.summary,
        comments: _detail?.comments ?? const [],
      );

  Future<List<AzureDevOpsIdentity>> _searchMentions(String query) {
    final project = _detail?.summary.project ?? widget.project;
    return AzureDevOpsService.instance.searchMentionIdentities(
      query: query,
      project: project,
    );
  }

  bool _loading = true;
  bool _submitting = false;
  bool _notificar = true;
  bool _commentExpanded = false;
  bool _autoPromptedMesaAyuda = false;
  MesaAyudaClosureData? _pendingMesaAyudaClosure;
  String? _error;

  AzureDevOpsWorkItemDetail? _detail;
  AzureDevOpsWorkItemTypeMetadata? _metadata;

  String get _effectiveWorkItemType =>
      _detail?.summary.workItemType ?? (widget.workItemType ?? '');

  String get _systemInfoFieldRef =>
      resolveSystemInfoFieldReferenceName(metadata: _metadata, detail: _detail);

  String get _currentSystemInfoRaw =>
      _detail?.readExtraField(_systemInfoFieldRef)?.toString() ?? '';

  bool get _needsMesaAyudaClosureNow =>
      _detail != null &&
      isMesaDeAyudaWorkItemType(_effectiveWorkItemType) &&
      isClosedOrDoneState(_detail!.summary.state) &&
      !hasMesaAyudaClosureText(_currentSystemInfoRaw);

  @override
  void initState() {
    super.initState();
    _estadoCtrl.text = (widget.initialState ?? '').trim();
    _metadata = AzureDevOpsService.instance.getCachedMetadataForProjectAndType(
      project: widget.project,
      workItemType: widget.workItemType,
    );
    _loadData();
  }

  @override
  void dispose() {
    _estadoCtrl.dispose();
    _motivoCtrl.dispose();
    _comentarioCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detailFuture = AzureDevOpsService.instance.getWorkItemDetail(
        widget.workItemId,
      );
      final metaFuture = _metadata != null
          ? Future.value(_metadata!)
          : AzureDevOpsService.instance
                .getWorkItemMetadata(
                  widget.workItemId,
                  fallbackProject: widget.project,
                )
                .then<AzureDevOpsWorkItemTypeMetadata?>((m) => m)
                .catchError((_) => null);

      final detail = await detailFuture;
      final resolvedProject = resolveAzureDevOpsProjectName(
        project: detail.summary.project ?? widget.project,
        areaPath: detail.summary.areaPath,
        url: detail.summary.webUrl,
      );
      var meta = await metaFuture;
      if ((meta == null || meta.states.isEmpty) &&
          detail.summary.workItemType.trim().isNotEmpty) {
        final cached = AzureDevOpsService.instance
            .getCachedMetadataForProjectAndType(
              project: resolvedProject,
              workItemType: detail.summary.workItemType,
            );
        if (cached != null && cached.states.isNotEmpty) {
          meta = cached;
        } else {
          try {
            meta = await AzureDevOpsService.instance.getWorkItemTypeMetadata(
              workItemType: detail.summary.workItemType,
              project: resolvedProject,
            );
          } catch (_) {
            // Fallback silencioso a estados conocidos del mismo proyecto.
          }
        }
      }
      if (!mounted) return;
      setState(() {
        _detail = detail;
        if (meta != null) _metadata = meta;
        if (_estadoCtrl.text.trim().isEmpty) {
          _estadoCtrl.text = detail.summary.state;
        }
        _loading = false;
      });
      if (!_autoPromptedMesaAyuda && _needsMesaAyudaClosureNow) {
        _autoPromptedMesaAyuda = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _openMesaAyudaClosureStandalone();
          }
        });
      }
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed && mounted) {
          await _loadData();
          return;
        }
      }
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  List<AzureDevOpsWorkItemStateOption> _buildStateOptions(String currentState) {
    final seen = <String>{};
    final result = <AzureDevOpsWorkItemStateOption>[];

    void addOption(AzureDevOpsWorkItemStateOption opt) {
      final key = opt.name.trim().toLowerCase();
      if (key.isEmpty || !seen.add(key)) return;
      result.add(opt);
    }

    final metadataStates = _metadata?.states ?? const [];
    if (metadataStates.isNotEmpty) {
      for (final st in metadataStates) {
        addOption(st);
      }
      if (currentState.trim().isNotEmpty) {
        addOption(AzureDevOpsWorkItemStateOption(name: currentState.trim()));
      }
      return result;
    }

    if (currentState.trim().isNotEmpty) {
      addOption(AzureDevOpsWorkItemStateOption(name: currentState.trim()));
    }
    for (final st in widget.knownStates) {
      addOption(AzureDevOpsWorkItemStateOption(name: st));
    }
    if (result.isEmpty) {
      for (final fallback in const ['Nuevo', 'En Curso', 'Prueba', 'Hecho']) {
        addOption(AzureDevOpsWorkItemStateOption(name: fallback));
      }
    }
    return result;
  }

  Future<void> _openMesaAyudaClosureStandalone() async {
    final detail = _detail;
    if (detail == null || _submitting) return;
    final fieldLabel = _metadata?.systemInfoField?.name.isNotEmpty == true
        ? _metadata!.systemInfoField!.name
        : 'System Info';

    final res = await showMesaAyudaClosureDialog(
      context,
      workItemId: widget.workItemId,
      workItemTitle: detail.summary.title,
      targetState: detail.summary.state,
      existingSystemInfo: _currentSystemInfoRaw,
      systemInfoFieldLabel: fieldLabel,
      isTransitioningState: false,
    );
    if (!mounted || res == null || !res.shouldSave) return;

    setState(() => _submitting = true);
    try {
      final fieldRef = _systemInfoFieldRef;
      final asHtml = isSystemInfoHtmlField(
        metadata: _metadata,
        existingRaw: _currentSystemInfoRaw,
      );
      final merged = appendMesaAyudaClosureToSystemInfo(
        existingRaw: _currentSystemInfoRaw,
        data: res.data!,
        asHtml: asHtml,
      );
      final updated = await AzureDevOpsService.instance.actualizarWorkItem(
        widget.workItemId,
        ticketDespliegueId: widget.ticketDespliegueId,
        camposAdicionalesJson: {fieldRef: merged},
        expectedRev: detail.summary.rev,
        notificarInvolucrados: _notificar,
      );
      if (!mounted) return;
      final nextExtra = Map<String, dynamic>.from(detail.extraFields);
      nextExtra[fieldRef] = merged;
      setState(() {
        _detail = detail.copyWith(summary: updated, extraFields: nextExtra);
      });
      AppToast.success('Detalle técnico guardado en $fieldLabel.');
      widget.onMutated?.call();
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed && mounted) {
          await _loadData();
        }
      } else if (e.isRevisionConflict) {
        AppToast.warning(
          'El Work Item cambió en Azure DevOps. Se recargó la última revisión.',
        );
        await _loadData();
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      if (mounted) {
        AppToast.error(e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _onStateSelected(String newState) async {
    final previousState = _estadoCtrl.text;
    setState(() => _estadoCtrl.text = newState);

    if (!isMesaDeAyudaWorkItemType(_effectiveWorkItemType) ||
        !isClosedOrDoneState(newState) ||
        hasMesaAyudaClosureText(_currentSystemInfoRaw) ||
        _pendingMesaAyudaClosure != null) {
      return;
    }

    final fieldLabel = _metadata?.systemInfoField?.name.isNotEmpty == true
        ? _metadata!.systemInfoField!.name
        : 'System Info';
    final closureRes = await showMesaAyudaClosureDialog(
      context,
      workItemId: widget.workItemId,
      workItemTitle: _detail?.summary.title ?? widget.workItemTitle,
      targetState: newState,
      existingSystemInfo: _currentSystemInfoRaw,
      systemInfoFieldLabel: fieldLabel,
      isTransitioningState: true,
    );
    if (!mounted) return;
    if (closureRes == null || closureRes.isCancelled) {
      setState(() => _estadoCtrl.text = previousState);
      return;
    }
    if (closureRes.shouldSave && closureRes.data != null) {
      setState(() => _pendingMesaAyudaClosure = closureRes.data);
    }
  }

  Future<void> _submit() async {
    final nuevoEstado = _estadoCtrl.text.trim();
    if (nuevoEstado.isEmpty) {
      AppToast.warning('Selecciona el nuevo estado del Work Item.');
      return;
    }

    final MesaAyudaClosureData? pendingClosureData =
        (isMesaDeAyudaWorkItemType(_effectiveWorkItemType) &&
            isClosedOrDoneState(nuevoEstado) &&
            !hasMesaAyudaClosureText(_currentSystemInfoRaw))
        ? _pendingMesaAyudaClosure
        : null;

    setState(() => _submitting = true);
    try {
      int? expectedRev = _detail?.summary.rev;
      if (pendingClosureData != null) {
        final fieldRef = _systemInfoFieldRef;
        final asHtml = isSystemInfoHtmlField(
          metadata: _metadata,
          existingRaw: _currentSystemInfoRaw,
        );
        final merged = appendMesaAyudaClosureToSystemInfo(
          existingRaw: _currentSystemInfoRaw,
          data: pendingClosureData,
          asHtml: asHtml,
        );
        final patched = await AzureDevOpsService.instance.actualizarWorkItem(
          widget.workItemId,
          ticketDespliegueId: widget.ticketDespliegueId,
          camposAdicionalesJson: {fieldRef: merged},
          expectedRev: expectedRev,
          notificarInvolucrados: false,
        );
        if (!mounted) return;
        expectedRev = patched.rev;
        if (_detail != null) {
          final nextExtra = Map<String, dynamic>.from(_detail!.extraFields);
          nextExtra[fieldRef] = merged;
          _detail = _detail!.copyWith(summary: patched, extraFields: nextExtra);
        }
        _pendingMesaAyudaClosure = null;
      }

      final rawStateComment = _comentarioCtrl.text.trim();
      final htmlStateComment = rawStateComment.isEmpty
          ? null
          : await formatTrackedDevOpsCommentToHtml(
              rawStateComment,
              tracker: _mentionTracker,
              project: resolveAzureDevOpsProjectName(
                project: _detail?.summary.project ?? widget.project,
                areaPath: _detail?.summary.areaPath,
                url: _detail?.summary.webUrl,
              ),
              mentionUsers: _detail != null
                  ? DevOpsUserMentionService.mentionsFromDetail(_detail!)
                  : const <DevOpsUserMention>[],
            );

      final updated = await AzureDevOpsService.instance.cambiarEstado(
        workItemId: widget.workItemId,
        ticketDespliegueId: widget.ticketDespliegueId,
        nuevoEstado: nuevoEstado,
        motivo: _motivoCtrl.text.trim().isEmpty
            ? null
            : _motivoCtrl.text.trim(),
        comentario: htmlStateComment,
        expectedRev: expectedRev,
        notificarInvolucrados: _notificar,
      );
      if (!mounted) return;
      AppToast.success(
        'Work Item #${updated.id} actualizado a "${updated.state}".',
      );
      widget.onMutated?.call();
      widget.onClose(updated);
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed && mounted) {
          await _submit();
          return;
        }
      } else if (e.isRevisionConflict) {
        AppToast.warning(
          'El Work Item cambió en Azure DevOps. Se recargó la última revisión.',
        );
        await _loadData();
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _buildStateDropdown(
    BuildContext context, {
    required String currentState,
    required List<AzureDevOpsWorkItemStateOption> options,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final selectedText = _estadoCtrl.text.trim();
    final selectedOption = options.firstWhere(
      (st) => st.name.trim().toLowerCase() == selectedText.toLowerCase(),
      orElse: () => AzureDevOpsWorkItemStateOption(name: selectedText),
    );
    final selectedColor =
        _parseQuickHexColor(selectedOption.color) ??
        _quickStateAccentColor(
          selectedText.isEmpty ? currentState : selectedText,
          cs,
        );

    return MenuAnchor(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(
          isDark ? const Color(0xFF25272E) : cs.surface,
        ),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        elevation: const WidgetStatePropertyAll(8),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.5 : 0.65),
            ),
          ),
        ),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(vertical: 4),
        ),
      ),
      menuChildren: options.map((st) {
        final isSelected =
            selectedText.toLowerCase() == st.name.trim().toLowerCase();
        final isCurrent =
            currentState.trim().toLowerCase() == st.name.trim().toLowerCase();
        final dotColor =
            _parseQuickHexColor(st.color) ??
            _quickStateAccentColor(st.name, cs);
        return MenuItemButton(
          onPressed: () {
            _onStateSelected(st.name);
          },
          style: ButtonStyle(
            minimumSize: const WidgetStatePropertyAll(Size(220, 36)),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            ),
            backgroundColor: WidgetStateProperty.resolveWith((states) {
              if (isSelected) {
                return cs.primary.withValues(alpha: isDark ? 0.18 : 0.1);
              }
              if (states.contains(WidgetState.hovered)) {
                return cs.onSurface.withValues(alpha: 0.06);
              }
              return Colors.transparent;
            }),
          ),
          child: Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  st.name,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
              ),
              if (isCurrent) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest.withValues(
                      alpha: isDark ? 0.7 : 0.85,
                    ),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    'Actual',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
              if (isSelected) ...[
                const SizedBox(width: 6),
                Icon(Icons.check_rounded, size: 15, color: cs.primary),
              ],
            ],
          ),
        );
      }).toList(),
      builder: (context, controller, child) {
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: InputDecorator(
            isFocused: controller.isOpen,
            decoration: InputDecoration(
              labelText: 'Nuevo estado',
              isDense: true,
              filled: true,
              fillColor: isDark
                  ? cs.surfaceContainerHighest.withValues(alpha: 0.45)
                  : cs.surfaceContainerLowest,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 11,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(
                  color: cs.outlineVariant.withValues(
                    alpha: isDark ? 0.45 : 0.7,
                  ),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide(color: cs.primary, width: 1.8),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: selectedColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    selectedText.isEmpty ? 'Seleccionar estado' : selectedText,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: selectedText.isEmpty
                          ? cs.onSurfaceVariant
                          : cs.onSurface,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Icon(
                  controller.isOpen
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 18,
                  color: cs.onSurfaceVariant,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final summary = _detail?.summary;
    final currentState = summary?.state ?? (widget.initialState ?? '');
    final title = summary?.title ?? (widget.workItemTitle ?? '');
    final workItemType = summary?.workItemType ?? (widget.workItemType ?? '');
    final options = _buildStateOptions(currentState);
    final selectedState = _estadoCtrl.text.trim();
    final isChanging =
        selectedState.isNotEmpty &&
        currentState.trim().isNotEmpty &&
        selectedState.toLowerCase() != currentState.trim().toLowerCase();

    final actionFooter = Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
      child: Row(
        children: [
          Flexible(
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: _submitting
                  ? null
                  : () => setState(() => _notificar = !_notificar),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Checkbox(
                    value: _notificar,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onChanged: _submitting
                        ? null
                        : (v) => setState(() => _notificar = v ?? true),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      'Notificar involucrados',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton(
            onPressed: _submitting ? null : () => widget.onClose(),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              foregroundColor: cs.onSurfaceVariant,
              side: BorderSide(
                color: cs.outlineVariant.withValues(alpha: isDark ? 0.5 : 0.8),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Text(
              'Cancelar',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
          ),
          const SizedBox(width: 10),
          FilledButton.icon(
            onPressed: (_loading || _submitting || _error != null)
                ? null
                : _submit,
            icon: _submitting
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.published_with_changes_rounded, size: 16),
            label: const Text(
              'Aplicar estado',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            style: FilledButton.styleFrom(
              backgroundColor: cs.primary,
              foregroundColor: cs.onPrimary,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ],
      ),
    );

    final subtitle = [
      if (workItemType.isNotEmpty) workItemType,
      if (title.isNotEmpty) title,
    ].join(' · ');

    return QuickActionFloatingWindowShell(
      title: 'Cambiar estado · Work Item #${widget.workItemId}',
      subtitle: subtitle,
      minimizedTitle: 'Estado #${widget.workItemId}',
      minimizedBadge: currentState.isNotEmpty ? currentState : null,
      icon: Icons.published_with_changes_rounded,
      accentColor: const Color(0xFF0078D4),
      initialWidth: 660,
      initialHeight: 540,
      minWidth: 500,
      minHeight: 380,
      canClose: !_submitting,
      onClose: () => widget.onClose(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Cuerpo
          if (_loading)
            const Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(strokeWidth: 2.2),
                    SizedBox(height: 12),
                    Text(
                      'Cargando estados del Work Item...',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ],
                ),
              ),
            )
          else if (_error != null)
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 32,
                        color: cs.error,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12.5, color: cs.error),
                      ),
                      const SizedBox(height: 14),
                      OutlinedButton.icon(
                        onPressed: _loadData,
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: const Text('Reintentar'),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else if (_commentExpanded)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: DevOpsMarkdownEditor(
                  key: ValueKey('quick-state-comment-${widget.workItemId}'),
                  title: 'Comentario del cambio de estado (opcional)',
                  referenceName: 'System.History',
                  helperText:
                      'Se registra en Discussion / Comentarios (System.History) junto al cambio de estado.',
                  icon: Icons.chat_bubble_outline_rounded,
                  controller: _comentarioCtrl,
                  hintText:
                      'Escribe el contexto del cambio de estado en Markdown (@ para mencionar, Ctrl+V o arrastra imágenes)...',
                  emptyPreviewText:
                      'Sin comentario para este cambio de estado.',
                  startInPreviewWhenNotEmpty: false,
                  minLines: 4,
                  maxLines: 12,
                  fillAvailableHeight: true,
                  showExpandToggle: true,
                  isExpanded: true,
                  onToggleExpand: () =>
                      setState(() => _commentExpanded = false),
                  onUploadImage: (fileName, bytes) => _uploadQuickInlineImage(
                    context: context,
                    workItemId: widget.workItemId,
                    fileName: fileName,
                    bytes: bytes,
                    project: _detail?.summary.project,
                  ),
                  mentionUsers: _detail != null
                      ? DevOpsUserMentionService.mentionsFromDetail(_detail!)
                      : const <DevOpsUserMention>[],
                  onSearchMentions: _searchMentions,
                  suggestedMentions: _localMentionSuggestions,
                  mentionTracker: _mentionTracker,
                  onChanged: () => setState(() {}),
                ),
              ),
            )
          else
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_needsMesaAyudaClosureNow) ...[
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: isDark
                              ? Colors.amber.shade900.withValues(alpha: 0.28)
                              : Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isDark
                                ? Colors.amber.shade700.withValues(alpha: 0.55)
                                : Colors.amber.shade300,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.support_agent_rounded,
                              size: 18,
                              color: isDark
                                  ? Colors.amber.shade200
                                  : Colors.amber.shade900,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Este ticket de Mesa de Ayuda está cerrado y aún no tiene el detalle técnico en System Info (opcional).',
                                style: TextStyle(
                                  fontSize: 11.6,
                                  color: isDark
                                      ? Colors.amber.shade100
                                      : Colors.amber.shade900,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.tonalIcon(
                              onPressed: _submitting
                                  ? null
                                  : _openMesaAyudaClosureStandalone,
                              icon: const Icon(
                                Icons.edit_note_rounded,
                                size: 15,
                              ),
                              label: const Text(
                                'Completar',
                                style: TextStyle(fontSize: 11.5),
                              ),
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ] else if (_pendingMesaAyudaClosure != null &&
                        isClosedOrDoneState(selectedState)) ...[
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: cs.primaryContainer.withValues(
                            alpha: isDark ? 0.25 : 0.45,
                          ),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: cs.primary.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.check_circle_outline_rounded,
                              size: 16,
                              color: cs.primary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Detalle técnico listo para anexarse en System Info al aplicar el estado.',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: _submitting
                                  ? null
                                  : () => setState(
                                      () => _pendingMesaAyudaClosure = null,
                                    ),
                              child: const Text(
                                'Quitar',
                                style: TextStyle(fontSize: 11.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 3,
                          child: _buildStateDropdown(
                            context,
                            currentState: currentState,
                            options: options,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          flex: 4,
                          child: TextField(
                            controller: _motivoCtrl,
                            style: const TextStyle(fontSize: 13),
                            decoration: InputDecoration(
                              labelText: 'Motivo (opcional)',
                              hintText: 'Ej: Pruebas QA aprobadas',
                              helperText: 'Se guarda en System.Reason',
                              helperStyle: TextStyle(
                                fontSize: 10.5,
                                color: cs.onSurfaceVariant,
                              ),
                              isDense: true,
                              filled: true,
                              fillColor: isDark
                                  ? cs.surfaceContainerHighest.withValues(
                                      alpha: 0.45,
                                    )
                                  : cs.surfaceContainerLowest,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 11,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(
                                  color: cs.outlineVariant.withValues(
                                    alpha: isDark ? 0.45 : 0.7,
                                  ),
                                ),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(
                                  color: cs.primary,
                                  width: 1.8,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (isChanging) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(
                            alpha: isDark ? 0.14 : 0.08,
                          ),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: cs.primary.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.compare_arrows_rounded,
                              size: 16,
                              color: cs.primary,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              currentState,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Icon(
                                Icons.arrow_forward_rounded,
                                size: 14,
                                color: cs.primary,
                              ),
                            ),
                            Text(
                              selectedState,
                              style: TextStyle(
                                fontSize: 12.2,
                                fontWeight: FontWeight.w700,
                                color: cs.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    DevOpsMarkdownEditor(
                      key: ValueKey('quick-state-comment-${widget.workItemId}'),
                      title: 'Comentario del cambio de estado (opcional)',
                      referenceName: 'System.History',
                      helperText:
                          'Se registra en Discussion / Comentarios (System.History) junto al cambio de estado.',
                      icon: Icons.chat_bubble_outline_rounded,
                      controller: _comentarioCtrl,
                      hintText:
                          'Escribe el contexto del cambio de estado en Markdown (@ para mencionar, Ctrl+V o arrastra imágenes)...',
                      emptyPreviewText:
                          'Sin comentario para este cambio de estado.',
                      startInPreviewWhenNotEmpty: false,
                      minLines: 4,
                      maxLines: 9,
                      showExpandToggle: true,
                      isExpanded: false,
                      onToggleExpand: () =>
                          setState(() => _commentExpanded = true),
                      onUploadImage: (fileName, bytes) =>
                          _uploadQuickInlineImage(
                            context: context,
                            workItemId: widget.workItemId,
                            fileName: fileName,
                            bytes: bytes,
                            project: _detail?.summary.project,
                          ),
                      mentionUsers: _detail != null
                          ? DevOpsUserMentionService.mentionsFromDetail(
                              _detail!,
                            )
                          : const <DevOpsUserMention>[],
                      onSearchMentions: _searchMentions,
                      suggestedMentions: _localMentionSuggestions,
                      mentionTracker: _mentionTracker,
                      onChanged: () => setState(() {}),
                    ),
                  ],
                ),
              ),
            ),

          Divider(
            height: 1,
            color: isDark
                ? const Color(0xFF333338)
                : cs.outlineVariant.withValues(alpha: 0.5),
          ),
          actionFooter,
        ],
      ),
    );
  }
}

// =============================================================================
// 2. DIÁLOGO RÁPIDO: CERTIFICACIÓN DEL WORK ITEM
// =============================================================================

class _AzureDevOpsCertificationDialog extends StatefulWidget {
  final int workItemId;
  final String? ticketDespliegueId;
  final String? project;
  final String? workItemTitle;
  final String? workItemType;
  final VoidCallback? onMutated;
  final void Function([AzureDevOpsWorkItemSummary? result]) onClose;

  const _AzureDevOpsCertificationDialog({
    required this.workItemId,
    this.ticketDespliegueId,
    this.project,
    this.workItemTitle,
    this.workItemType,
    this.onMutated,
    required this.onClose,
  });

  @override
  State<_AzureDevOpsCertificationDialog> createState() =>
      _AzureDevOpsCertificationDialogState();
}

class _AzureDevOpsCertificationDialogState
    extends State<_AzureDevOpsCertificationDialog> {
  final TextEditingController _certificacionCtrl = TextEditingController();
  final TextEditingController _auditoriaCtrl = TextEditingController();

  bool _loading = true;
  bool _submitting = false;
  bool _editorExpanded = false;
  bool _origWasHtml = false;
  String _origCertificacion = '';
  String? _error;

  AzureDevOpsWorkItemDetail? _detail;
  AzureDevOpsWorkItemTypeMetadata? _metadata;
  AzureDevOpsWorkItemFieldDefinition? _certField;

  @override
  void initState() {
    super.initState();
    _metadata = AzureDevOpsService.instance.getCachedMetadataForProjectAndType(
      project: widget.project,
      workItemType: widget.workItemType,
    );
    _loadData();
  }

  @override
  void dispose() {
    _certificacionCtrl.dispose();
    _auditoriaCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detailFuture = AzureDevOpsService.instance.getWorkItemDetail(
        widget.workItemId,
      );
      final metaFuture = _metadata != null
          ? Future.value(_metadata!)
          : AzureDevOpsService.instance.getWorkItemMetadata(
              widget.workItemId,
              fallbackProject: widget.project,
            );

      final detail = await detailFuture;
      final meta = await metaFuture;
      if (!mounted) return;
      DevOpsUserMentionService.instance.registerFromWorkItemDetail(detail);

      final certField = meta.certificationField;
      String initialMd = '';
      bool wasHtml = false;
      if (certField != null && !certField.isBoolean) {
        final raw =
            detail.readExtraField(certField.referenceName)?.toString() ?? '';
        wasHtml =
            (certField.type?.toLowerCase() == 'html') ||
            containsDevOpsHtml(raw);
        initialMd = normalizeDevOpsRichTextToMarkdown(raw);
      }

      setState(() {
        _detail = detail;
        _metadata = meta;
        _certField = certField;
        _origWasHtml = wasHtml;
        _origCertificacion = initialMd;
        _certificacionCtrl.text = initialMd;
        _loading = false;
      });
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed && mounted) {
          await _loadData();
          return;
        }
      }
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _submit() async {
    final certField = _certField;
    if (certField == null || certField.isBoolean) return;

    final currentText = _certificacionCtrl.text;
    final auditText = _auditoriaCtrl.text.trim();
    if (currentText == _origCertificacion && auditText.isEmpty) {
      AppToast.info('No hay cambios pendientes en la certificación.');
      return;
    }

    setState(() => _submitting = true);
    try {
      final saveAsHtml = shouldSaveDevOpsFieldAsHtml(
        fieldType: certField.type,
        originalWasHtml: _origWasHtml,
        currentMarkdown: currentText,
        hasAllowedValues: certField.allowedValues.isNotEmpty,
      );
      final resolvedProject = resolveAzureDevOpsProjectName(
        project: _detail?.summary.project ?? widget.project,
        areaPath: _detail?.summary.areaPath,
        url: _detail?.summary.webUrl,
      );
      final mentionList = _detail != null
          ? DevOpsUserMentionService.mentionsFromDetail(_detail!)
          : const <DevOpsUserMention>[];
      final valueToSend = saveAsHtml
          ? await formatDevOpsCommentToHtml(
              currentText,
              project: resolvedProject,
              mentionUsers: mentionList,
            )
          : currentText;
      final htmlAuditComment = auditText.isEmpty
          ? null
          : await formatDevOpsCommentToHtml(
              auditText,
              project: resolvedProject,
              mentionUsers: mentionList,
            );
      final updated = await AzureDevOpsService.instance.actualizarWorkItem(
        widget.workItemId,
        camposAdicionalesJson: {certField.referenceName: valueToSend},
        comentario: htmlAuditComment,
        expectedRev: _detail?.summary.rev,
      );
      if (!mounted) return;
      AppToast.success(
        'Certificación de Work Item #${updated.id} guardada correctamente.',
      );
      widget.onMutated?.call();
      widget.onClose(updated);
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed && mounted) {
          await _submit();
          return;
        }
      } else if (e.isRevisionConflict) {
        AppToast.warning(
          'El Work Item cambió en Azure DevOps. Se recargó la última revisión.',
        );
        await _loadData();
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _buildAllowedChips(AzureDevOpsWorkItemFieldDefinition field) {
    if (field.allowedValues.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: field.allowedValues.map((val) {
          final selected =
              _certificacionCtrl.text.trim().toLowerCase() == val.toLowerCase();
          return ChoiceChip(
            label: Text(val, style: const TextStyle(fontSize: 11.5)),
            selected: selected,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => setState(() => _certificacionCtrl.text = val),
          );
        }).toList(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final summary = _detail?.summary;
    final title = summary?.title ?? (widget.workItemTitle ?? '');
    final workItemType = summary?.workItemType ?? (widget.workItemType ?? '');
    final certField = _certField;
    final hasEditableCertBox = certField != null && !certField.isBoolean;
    final isModified = _certificacionCtrl.text != _origCertificacion;

    final subtitle = [
      if (workItemType.isNotEmpty) workItemType,
      if (title.isNotEmpty) title,
    ].join(' · ');

    return QuickActionFloatingWindowShell(
      title: 'Certificación · Work Item #${widget.workItemId}',
      subtitle: subtitle,
      minimizedTitle: 'Certificación #${widget.workItemId}',
      minimizedBadge: isModified ? 'Editado' : null,
      icon: Icons.verified_outlined,
      accentColor: Colors.teal.shade400,
      initialWidth: 680,
      initialHeight: 560,
      minWidth: 500,
      minHeight: 380,
      canClose: !_submitting,
      onClose: () => widget.onClose(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Cuerpo
          if (_loading)
            const Expanded(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(strokeWidth: 2.2),
                    SizedBox(height: 12),
                    Text(
                      'Cargando certificación del Work Item...',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ],
                ),
              ),
            )
          else if (_error != null)
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 32,
                        color: cs.error,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12.5, color: cs.error),
                      ),
                      const SizedBox(height: 14),
                      OutlinedButton.icon(
                        onPressed: _loadData,
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: const Text('Reintentar'),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else if (!hasEditableCertBox)
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.amber.shade900.withValues(alpha: 0.30)
                          : Colors.amber.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isDark
                            ? Colors.amber.shade700.withValues(alpha: 0.6)
                            : Colors.amber.shade300,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          size: 18,
                          color: isDark
                              ? Colors.amber.shade200
                              : Colors.amber.shade900,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'El tipo de Work Item "${workItemType.isNotEmpty ? workItemType : 'actual'}" '
                            'no cuenta con una caja de comentarios de Certificación.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: isDark
                                  ? Colors.amber.shade100
                                  : Colors.amber.shade900,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else if (_editorExpanded)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: DevOpsMarkdownEditor(
                  key: ValueKey(
                    'quick-cert-${widget.workItemId}-${certField.referenceName}',
                  ),
                  title: certField.name.isNotEmpty
                      ? certField.name
                      : 'Certificación',
                  referenceName: certField.referenceName,
                  icon: Icons.verified_outlined,
                  controller: _certificacionCtrl,
                  hintText:
                      'Escribe el detalle de certificación en Markdown (Ctrl+V o arrastra imágenes)...',
                  isModified: isModified,
                  startInPreviewWhenNotEmpty: false,
                  minLines: 6,
                  maxLines: 14,
                  fillAvailableHeight: true,
                  showExpandToggle: true,
                  isExpanded: true,
                  onToggleExpand: () => setState(() => _editorExpanded = false),
                  onUploadImage: (fileName, bytes) => _uploadQuickInlineImage(
                    context: context,
                    workItemId: widget.workItemId,
                    fileName: fileName,
                    bytes: bytes,
                    project: _detail?.summary.project,
                  ),
                  onChanged: () => setState(() {}),
                  footer: certField.allowedValues.isEmpty
                      ? null
                      : Padding(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                          child: _buildAllowedChips(certField),
                        ),
                ),
              ),
            )
          else
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DevOpsMarkdownEditor(
                      key: ValueKey(
                        'quick-cert-${widget.workItemId}-${certField.referenceName}',
                      ),
                      title: certField.name.isNotEmpty
                          ? certField.name
                          : 'Certificación',
                      referenceName: certField.referenceName,
                      helperText:
                          'Se guarda en el campo ${certField.referenceName} del Work Item.',
                      icon: Icons.verified_outlined,
                      controller: _certificacionCtrl,
                      hintText:
                          'Escribe el detalle de certificación en Markdown (Ctrl+V o arrastra imágenes)...',
                      isModified: isModified,
                      startInPreviewWhenNotEmpty: false,
                      minLines: 5,
                      maxLines: 12,
                      showExpandToggle: true,
                      isExpanded: false,
                      onToggleExpand: () =>
                          setState(() => _editorExpanded = true),
                      onUploadImage: (fileName, bytes) =>
                          _uploadQuickInlineImage(
                            context: context,
                            workItemId: widget.workItemId,
                            fileName: fileName,
                            bytes: bytes,
                            project: _detail?.summary.project,
                          ),
                      mentionUsers: _detail != null
                          ? DevOpsUserMentionService.mentionsFromDetail(
                              _detail!,
                            )
                          : const <DevOpsUserMention>[],
                      onChanged: () => setState(() {}),
                    ),
                    _buildAllowedChips(certField),
                    const SizedBox(height: 12),
                    DevOpsMarkdownEditor(
                      title: 'Comentario de auditoría (opcional)',
                      icon: Icons.history_edu_outlined,
                      controller: _auditoriaCtrl,
                      hintText:
                          'Se agrega en Discussion / Comentarios al guardar (usa @ para mencionar o pega imágenes con Ctrl+V)...',
                      startInPreviewWhenNotEmpty: false,
                      minLines: 2,
                      maxLines: 5,
                      onUploadImage: (fileName, bytes) =>
                          _uploadQuickInlineImage(
                            context: context,
                            workItemId: widget.workItemId,
                            fileName: fileName,
                            bytes: bytes,
                            project: _detail?.summary.project,
                          ),
                      mentionUsers: _detail != null
                          ? DevOpsUserMentionService.mentionsFromDetail(
                              _detail!,
                            )
                          : const <DevOpsUserMention>[],
                      onChanged: () => setState(() {}),
                    ),
                  ],
                ),
              ),
            ),

          Divider(
            height: 1,
            color: isDark
                ? const Color(0xFF333338)
                : cs.outlineVariant.withValues(alpha: 0.5),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                OutlinedButton(
                  onPressed: _submitting ? null : () => widget.onClose(),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 11,
                    ),
                    foregroundColor: cs.onSurfaceVariant,
                    side: BorderSide(
                      color: cs.outlineVariant.withValues(
                        alpha: isDark ? 0.5 : 0.8,
                      ),
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text(
                    'Cancelar',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                ),
                if (hasEditableCertBox) ...[
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: (_loading || _submitting || _error != null)
                        ? null
                        : _submit,
                    icon: _submitting
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.verified_rounded, size: 16),
                    label: const Text(
                      'Guardar certificación',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: cs.primary,
                      foregroundColor: cs.onPrimary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 11,
                      ),
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Ventana flotante tipo chat: Histórico de comentarios + Caja de envío
// ---------------------------------------------------------------------------

class _AzureDevOpsCommentsDialog extends StatefulWidget {
  final int workItemId;
  final String? ticketDespliegueId;
  final String? workItemTitle;
  final String? workItemType;
  final int initialTabIndex;
  final VoidCallback? onMutated;
  final void Function([bool? result]) onClose;

  const _AzureDevOpsCommentsDialog({
    required this.workItemId,
    required this.onClose,
    this.ticketDespliegueId,
    this.workItemTitle,
    this.workItemType,
    this.initialTabIndex = 0,
    this.onMutated,
  });

  @override
  State<_AzureDevOpsCommentsDialog> createState() =>
      _AzureDevOpsCommentsDialogState();
}

class _AzureDevOpsCommentsDialogState
    extends State<_AzureDevOpsCommentsDialog> {
  final _comentarioCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final DevOpsMentionTracker _mentionTracker = DevOpsMentionTracker();

  List<AzureDevOpsIdentity> get _localMentionSuggestions =>
      buildLocalMentionsFromWorkItem(
        summary: _detail?.summary,
        comments: _detail?.comments ?? const [],
      );

  Future<List<AzureDevOpsIdentity>> _searchMentions(String query) {
    return AzureDevOpsService.instance.searchMentionIdentities(
      query: query,
      project: _detail?.summary.project,
    );
  }

  bool _loading = true;
  bool _submitting = false;
  int? _deletingCommentId;
  bool _notificar = true;
  bool _editorExpanded = false;
  bool _didMutate = false;
  String? _error;
  AzureDevOpsWorkItemDetail? _detail;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    _comentarioCtrl.dispose();
    super.dispose();
  }

  void _scrollToBottom({bool animated = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      final maxExtent = _scrollCtrl.position.maxScrollExtent;
      if (animated) {
        _scrollCtrl.animateTo(
          maxExtent,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      } else {
        _scrollCtrl.jumpTo(maxExtent);
      }
    });
  }

  Future<void> _loadData({bool scrollToEnd = true}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await AzureDevOpsService.instance.getWorkItemDetail(
        widget.workItemId,
      );
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loading = false;
      });
      if (scrollToEnd && detail.comments.isNotEmpty) {
        _scrollToBottom(animated: false);
      }
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed == true && mounted) {
          await _loadData(scrollToEnd: scrollToEnd);
          return;
        }
      }
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _submitComment() async {
    final text = _comentarioCtrl.text.trim();
    if (text.isEmpty) {
      AppToast.warning('Escribe un comentario antes de enviar');
      return;
    }
    setState(() => _submitting = true);
    try {
      final htmlComment = await formatTrackedDevOpsCommentToHtml(
        text,
        tracker: _mentionTracker,
        project: resolveAzureDevOpsProjectName(
          project: _detail?.summary.project,
          areaPath: _detail?.summary.areaPath,
          url: _detail?.summary.webUrl,
        ),
        mentionUsers: _detail != null
            ? DevOpsUserMentionService.mentionsFromDetail(_detail!)
            : const <DevOpsUserMention>[],
      );
      final created = await AzureDevOpsService.instance.agregarComentario(
        widget.workItemId,
        comentario: htmlComment,
        ticketDespliegueId: widget.ticketDespliegueId,
        notificarInvolucrados: _notificar,
      );
      if (!mounted) return;
      _comentarioCtrl.clear();
      _mentionTracker.clear();
      _didMutate = true;
      _editorExpanded = false;
      widget.onMutated?.call();
      AppToast.success(
        'Comentario agregado al Work Item #${widget.workItemId}',
      );
      final current = _detail;
      if (current != null) {
        setState(() {
          _detail = current.copyWith(comments: [...current.comments, created]);
        });
      }
      _scrollToBottom(animated: true);
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed == true && mounted) {
          setState(() => _submitting = false);
          await _submitComment();
          return;
        }
      }
      AppToast.error(e.message);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _deleteComment(AzureDevOpsComment comment) async {
    final commentId = comment.id;
    if (commentId <= 0 || _deletingCommentId != null) return;

    final own = _isOwnComment(comment);
    final author =
        comment.createdBy ?? comment.createdByEmail ?? 'otro usuario';
    final confirmed = await showFloatingDialog<bool>(
      context,
      (ctx, close) => AlertDialog(
        title: const Text('Eliminar comentario'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '¿Seguro que deseas eliminar este comentario del Work Item? '
              'Esta acción no se puede deshacer.',
            ),
            if (!own) ...[
              const SizedBox(height: 10),
              Text(
                'Este comentario pertenece a otro usuario ($author).',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(ctx).colorScheme.error,
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => close(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => close(true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _deletingCommentId = commentId);
    try {
      await AzureDevOpsService.instance.eliminarComentario(
        widget.workItemId,
        commentId,
        ticketDespliegueId: widget.ticketDespliegueId,
        notificarInvolucrados: _notificar,
      );
      if (!mounted) return;
      _didMutate = true;
      widget.onMutated?.call();
      final current = _detail;
      if (current != null) {
        setState(() {
          _detail = current.copyWith(
            comments: current.comments
                .where((item) => item.id != commentId)
                .toList(),
          );
        });
      }
      AppToast.success('Comentario eliminado');
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed == true && mounted) {
          setState(() => _deletingCommentId = null);
          await _deleteComment(comment);
          return;
        }
      }
      AppToast.error(e.message);
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _deletingCommentId = null);
    }
  }

  bool _isOwnComment(AzureDevOpsComment c) {
    final meName = (_detail?.summary.assignedTo ?? '').trim().toLowerCase();
    final meEmail = (_detail?.summary.assignedToEmail ?? '')
        .trim()
        .toLowerCase();
    final author = (c.createdBy ?? '').trim().toLowerCase();
    final email = (c.createdByEmail ?? '').trim().toLowerCase();
    if (meEmail.isNotEmpty && email == meEmail) return true;
    if (meName.isNotEmpty && author == meName) return true;
    return false;
  }

  DateTime? _parseIsoDate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    return DateTime.tryParse(raw.trim());
  }

  String _formatDateLabel(String? raw) {
    final dt = _parseIsoDate(raw);
    if (dt == null) return raw ?? '';
    final local = dt.toLocal();
    final diff = DateTime.now().difference(local);
    if (diff.inSeconds < 60) return 'Hace un momento';
    if (diff.inMinutes < 60) return 'Hace ${diff.inMinutes} min';
    if (diff.inHours < 24) return 'Hace ${diff.inHours} h';
    if (diff.inDays < 7) return 'Hace ${diff.inDays} d';
    final dd = local.day.toString().padLeft(2, '0');
    final mm = local.month.toString().padLeft(2, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    final mi = local.minute.toString().padLeft(2, '0');
    return '$dd/$mm/${local.year} $hh:$mi';
  }

  String _formatFullDate(String? raw) {
    final dt = _parseIsoDate(raw);
    if (dt == null) return raw ?? '';
    final local = dt.toLocal();
    final dd = local.day.toString().padLeft(2, '0');
    final mm = local.month.toString().padLeft(2, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    final mi = local.minute.toString().padLeft(2, '0');
    return '$dd/$mm/${local.year} $hh:$mi';
  }

  Widget _buildAvatar(String name, bool isDark) {
    const palette = <Color>[
      Color(0xFF0078D4),
      Color(0xFF107C10),
      Color(0xFF8764B8),
      Color(0xFFD83B01),
      Color(0xFF038387),
      Color(0xFFC239B3),
      Color(0xFF4F6BED),
      Color(0xFFCA5010),
    ];
    final clean = name.trim();
    final parts = clean
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    final initials = parts.isEmpty
        ? '?'
        : parts.length == 1
        ? parts.first
              .substring(0, parts.first.length >= 2 ? 2 : 1)
              .toUpperCase()
        : '${parts.first[0]}${parts.last[0]}'.toUpperCase();
    final color = palette[clean.hashCode.abs() % palette.length];
    return CircleAvatar(
      radius: 14,
      backgroundColor: color.withValues(alpha: isDark ? 0.28 : 0.16),
      child: Text(
        initials,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Widget _buildChatFeed(ColorScheme cs, bool isDark) {
    final comments = _detail?.comments ?? const <AzureDevOpsComment>[];
    if (comments.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.chat_bubble_outline_rounded,
                size: 36,
                color: cs.onSurfaceVariant.withValues(alpha: 0.45),
              ),
              const SizedBox(height: 10),
              Text(
                'Sin comentarios registrados.',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Escribe tu primer comentario abajo usando Markdown, emojis o imágenes.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      controller: _scrollCtrl,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      itemCount: comments.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final c = comments[index];
        final author = c.createdBy ?? c.createdByEmail ?? 'Usuario';
        final own = _isOwnComment(c);
        final createdDt = _parseIsoDate(c.createdDate);
        final modifiedDt = _parseIsoDate(c.modifiedDate);
        final edited =
            createdDt != null &&
            modifiedDt != null &&
            modifiedDt.isAfter(createdDt.add(const Duration(seconds: 5)));

        final bubbleColor = own
            ? cs.primaryContainer.withValues(alpha: isDark ? 0.28 : 0.35)
            : (isDark ? const Color(0xFF262830) : cs.surfaceContainerLowest);
        final borderColor = own
            ? cs.primary.withValues(alpha: isDark ? 0.48 : 0.35)
            : cs.outlineVariant.withValues(alpha: isDark ? 0.38 : 0.65);

        return Align(
          alignment: own ? Alignment.centerRight : Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!own) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: _buildAvatar(author, isDark),
                  ),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Container(
                    decoration: BoxDecoration(
                      color: bubbleColor,
                      borderRadius: BorderRadius.only(
                        topLeft: Radius.circular(own ? 14 : 4),
                        topRight: Radius.circular(own ? 4 : 14),
                        bottomLeft: const Radius.circular(14),
                        bottomRight: const Radius.circular(14),
                      ),
                      border: Border.all(color: borderColor),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                          decoration: BoxDecoration(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.03)
                                : Colors.black.withValues(alpha: 0.025),
                            borderRadius: BorderRadius.only(
                              topLeft: Radius.circular(own ? 13 : 3),
                              topRight: Radius.circular(own ? 3 : 13),
                            ),
                            border: Border(
                              bottom: BorderSide(
                                color: cs.outlineVariant.withValues(
                                  alpha: 0.25,
                                ),
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Wrap(
                                  spacing: 6,
                                  runSpacing: 2,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      author,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: cs.onSurface,
                                      ),
                                    ),
                                    if (own)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 1,
                                        ),
                                        decoration: BoxDecoration(
                                          color: cs.primary.withValues(
                                            alpha: 0.16,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                        child: Text(
                                          'Tú',
                                          style: TextStyle(
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w700,
                                            color: cs.primary,
                                          ),
                                        ),
                                      ),
                                    if (edited)
                                      Text(
                                        '(editado)',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontStyle: FontStyle.italic,
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              if (c.createdDate != null)
                                Tooltip(
                                  message: _formatFullDate(c.createdDate),
                                  child: Text(
                                    _formatDateLabel(c.createdDate),
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              const SizedBox(width: 4),
                              IconButton(
                                tooltip: 'Copiar comentario',
                                visualDensity: VisualDensity.compact,
                                constraints: const BoxConstraints(
                                  minWidth: 24,
                                  minHeight: 24,
                                ),
                                padding: EdgeInsets.zero,
                                icon: Icon(
                                  Icons.copy_rounded,
                                  size: 13,
                                  color: cs.onSurfaceVariant,
                                ),
                                onPressed: () {
                                  final md = normalizeDevOpsRichTextToMarkdown(
                                    c.text,
                                  );
                                  Clipboard.setData(ClipboardData(text: md));
                                  AppToast.success(
                                    'Comentario copiado al portapapeles',
                                  );
                                },
                              ),
                              if (c.id > 0)
                                _deletingCommentId == c.id
                                    ? const Padding(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: 6,
                                        ),
                                        child: SizedBox(
                                          width: 13,
                                          height: 13,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.8,
                                          ),
                                        ),
                                      )
                                    : IconButton(
                                        tooltip: 'Eliminar comentario',
                                        visualDensity: VisualDensity.compact,
                                        constraints: const BoxConstraints(
                                          minWidth: 24,
                                          minHeight: 24,
                                        ),
                                        padding: EdgeInsets.zero,
                                        icon: Icon(
                                          Icons.delete_outline_rounded,
                                          size: 14,
                                          color: cs.error.withValues(
                                            alpha: 0.85,
                                          ),
                                        ),
                                        onPressed: _deletingCommentId != null
                                            ? null
                                            : () => _deleteComment(c),
                                      ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                          child: DevOpsMarkdownView(
                            data: c.text,
                            fontSize: 12.5,
                            lineHeight: 1.46,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (own) ...[
                  const SizedBox(width: 8),
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: _buildAvatar(author, isDark),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildComposerDock(ColorScheme cs, bool isDark) {
    final hasText = _comentarioCtrl.text.trim().isNotEmpty;
    final footerRow = Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
      child: Row(
        children: [
          Flexible(
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: _submitting
                  ? null
                  : () => setState(() => _notificar = !_notificar),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Checkbox(
                    value: _notificar,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onChanged: _submitting
                        ? null
                        : (v) => setState(() => _notificar = v ?? true),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      'Notificar involucrados',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            'Ctrl+Enter',
            style: TextStyle(
              fontSize: 10.5,
              color: cs.onSurfaceVariant.withValues(alpha: 0.7),
            ),
          ),
          const SizedBox(width: 10),
          FilledButton.icon(
            onPressed: (_loading || _submitting || !hasText)
                ? null
                : _submitComment,
            icon: _submitting
                ? const SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.send_rounded, size: 14),
            label: Text(
              'Comentar #${widget.workItemId}',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            style: FilledButton.styleFrom(
              backgroundColor: cs.primary,
              foregroundColor: cs.onPrimary,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ],
      ),
    );

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1A1B20) : cs.surfaceContainerLow,
        border: Border(
          top: BorderSide(
            color: isDark
                ? const Color(0xFF333338)
                : cs.outlineVariant.withValues(alpha: 0.55),
          ),
        ),
      ),
      child: DevOpsMarkdownEditor(
        key: ValueKey('quick-comment-editor-${widget.workItemId}'),
        title: 'Nuevo comentario',
        referenceName: 'System.History',
        icon: Icons.add_comment_outlined,
        controller: _comentarioCtrl,
        hintText:
            'Escribe un comentario en Markdown (@ para mencionar, Ctrl+Enter para enviar)...',
        minLines: _editorExpanded ? 6 : 2,
        maxLines: _editorExpanded ? 14 : 4,
        fillAvailableHeight: _editorExpanded,
        showExpandToggle: true,
        isExpanded: _editorExpanded,
        onToggleExpand: () =>
            setState(() => _editorExpanded = !_editorExpanded),
        onSubmitShortcut: _submitting ? null : _submitComment,
        onUploadImage: (fileName, bytes) => _uploadQuickInlineImage(
          context: context,
          workItemId: widget.workItemId,
          fileName: fileName,
          bytes: bytes,
          project: _detail?.summary.project,
        ),
        mentionUsers: _detail != null
            ? DevOpsUserMentionService.mentionsFromDetail(_detail!)
            : const <DevOpsUserMention>[],
        onSearchMentions: _searchMentions,
        suggestedMentions: _localMentionSuggestions,
        mentionTracker: _mentionTracker,
        onChanged: () => setState(() {}),
        footer: footerRow,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final summary = _detail?.summary;
    final title = summary?.title ?? (widget.workItemTitle ?? '');
    final workItemType = summary?.workItemType ?? (widget.workItemType ?? '');
    final commentsCount = _detail?.comments.length ?? 0;

    final subtitle = [
      if (workItemType.isNotEmpty) workItemType,
      if (title.isNotEmpty) title,
    ].join(' · ');

    return QuickActionFloatingWindowShell(
      title: 'Comentarios · Work Item #${widget.workItemId}',
      subtitle: subtitle,
      minimizedTitle: 'Chat #${widget.workItemId}',
      minimizedBadge: '$commentsCount',
      icon: Icons.forum_outlined,
      accentColor: Colors.amber.shade700,
      initialWidth: 740,
      initialHeight: 620,
      minWidth: 520,
      minHeight: 420,
      canClose: !_submitting,
      onClose: () => widget.onClose(_didMutate),
      headerExtraActions: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
          ),
          child: Text(
            '$commentsCount ${commentsCount == 1 ? 'mensaje' : 'mensajes'}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: 4),
        _HeaderWindowControlButton(
          icon: Icons.refresh_rounded,
          tooltip: 'Refrescar comentarios',
          onTap: _loading ? null : () => _loadData(scrollToEnd: false),
        ),
      ],
      child: _loading
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: cs.primary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Cargando comentarios...',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            )
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 32,
                      color: cs.error,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12.5, color: cs.error),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () => _loadData(),
                      icon: const Icon(Icons.refresh_rounded, size: 15),
                      label: const Text('Reintentar'),
                    ),
                  ],
                ),
              ),
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                final composerMaxHeight = _editorExpanded
                    ? constraints.maxHeight
                    : (constraints.maxHeight * 0.62).clamp(160.0, 340.0);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!_editorExpanded)
                      Expanded(
                        child: Container(
                          color: isDark
                              ? const Color(0xFF191A1F)
                              : cs.surfaceContainerLowest.withValues(
                                  alpha: 0.55,
                                ),
                          child: _buildChatFeed(cs, isDark),
                        ),
                      ),
                    if (_editorExpanded)
                      Expanded(child: _buildComposerDock(cs, isDark))
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: composerMaxHeight,
                        ),
                        child: _buildComposerDock(cs, isDark),
                      ),
                  ],
                );
              },
            ),
    );
  }
}

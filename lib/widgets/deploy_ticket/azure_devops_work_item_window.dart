import 'package:flutter/material.dart';

import '../constellation_background.dart';
import '../floating_window.dart';
import 'azure_devops_work_item_panel.dart';

/// Abre el panel de Work Item de Azure DevOps en una ventana flotante amplia
/// con soporte completo de arrastre, redimensionamiento, minimizado al dock y
/// maximizado, siguiendo el mismo estilo de los demás modales de la app.
VoidCallback showAzureDevOpsWorkItemWindow(
  BuildContext context, {
  required int workItemId,
  String? title,
  String? ticketDespliegueId,
  List<String> knownStates = const [],
  int initialTabIndex = 0,
  bool startLarge = true,
  VoidCallback? onMutated,
  VoidCallback? onOpenLocalTicket,
}) {
  return showFloatingWindow(
    context,
    (close) => AzureDevOpsWorkItemWindow(
      workItemId: workItemId,
      title: title,
      ticketDespliegueId: ticketDespliegueId,
      knownStates: knownStates,
      initialTabIndex: initialTabIndex,
      startLarge: startLarge,
      onMutated: onMutated,
      onOpenLocalTicket: onOpenLocalTicket,
      onClose: close,
    ),
  );
}

class AzureDevOpsWorkItemWindow extends StatefulWidget {
  final int workItemId;
  final String? title;
  final String? ticketDespliegueId;
  final List<String> knownStates;
  final int initialTabIndex;
  final bool startLarge;
  final VoidCallback? onMutated;
  final VoidCallback? onOpenLocalTicket;
  final VoidCallback onClose;

  const AzureDevOpsWorkItemWindow({
    super.key,
    required this.workItemId,
    this.title,
    this.ticketDespliegueId,
    this.knownStates = const [],
    this.initialTabIndex = 0,
    this.startLarge = true,
    this.onMutated,
    this.onOpenLocalTicket,
    required this.onClose,
  });

  @override
  State<AzureDevOpsWorkItemWindow> createState() =>
      _AzureDevOpsWorkItemWindowState();
}

class _AzureDevOpsWorkItemWindowState extends State<AzureDevOpsWorkItemWindow> {
  static const double _minW = 640;
  static const double _minH = 480;

  bool _minimized = false;
  bool _maximized = false;
  int? _slot;
  Offset _position = Offset.zero;
  double? _winW;
  double? _winH;
  double _restoreW = 1040;
  double _restoreH = 780;
  Offset _restorePos = Offset.zero;
  Duration _anim = Duration.zero;
  bool _initialized = false;

  @override
  void dispose() {
    FloatingWindowSlots.release(_slot);
    super.dispose();
  }

  void _ensureInitialGeometry(Size screen) {
    if (_initialized) return;
    _initialized = true;
    final maxW = (screen.width - 24).clamp(_minW, double.infinity);
    final maxH = (screen.height - 24).clamp(_minH, double.infinity);
    final w = widget.startLarge
        ? (screen.width * 0.94).clamp(_minW, maxW)
        : (screen.width - 64).clamp(_minW, 1080.0);
    final h = widget.startLarge
        ? (screen.height * 0.92).clamp(_minH, maxH)
        : (screen.height - 64).clamp(_minH, 800.0);
    _winW = w;
    _winH = h;
    _restoreW = (screen.width - 64).clamp(_minW, 1080.0);
    _restoreH = (screen.height - 64).clamp(_minH, 800.0);
    _position = Offset(
      ((screen.width - w) / 2).clamp(12.0, screen.width - 120),
      ((screen.height - h) / 2).clamp(12.0, screen.height - 120),
    );
    _restorePos = Offset(
      ((screen.width - _restoreW) / 2).clamp(12.0, screen.width - 120),
      ((screen.height - _restoreH) / 2).clamp(12.0, screen.height - 120),
    );
  }

  void _toggleMinimize() {
    setState(() {
      _anim = const Duration(milliseconds: 180);
      if (_minimized) {
        FloatingWindowSlots.release(_slot);
        _slot = null;
        _minimized = false;
      } else {
        _slot ??= FloatingWindowSlots.take();
        _minimized = true;
      }
    });
  }

  void _toggleMaximize(Size screen) {
    setState(() {
      _anim = const Duration(milliseconds: 180);
      if (_minimized) {
        FloatingWindowSlots.release(_slot);
        _slot = null;
        _minimized = false;
      }
      if (_maximized) {
        _maximized = false;
        _winW = _restoreW;
        _winH = _restoreH;
        _position = _restorePos;
      } else {
        _restoreW = _winW ?? 1040;
        _restoreH = _winH ?? 780;
        _restorePos = _position;
        _maximized = true;
      }
    });
  }

  void _close() {
    FloatingWindowSlots.release(_slot);
    _slot = null;
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    _ensureInitialGeometry(screen);

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    if (_minimized) {
      final slot = _slot ?? 0;
      final (left, top) = FloatingWindowSlots.offsetFor(slot, screen);
      return Stack(
        children: [
          AnimatedPositioned(
            duration: _anim,
            curve: Curves.easeOutCubic,
            left: left,
            top: top,
            width: FloatingWindowSlots.barW,
            height: FloatingWindowSlots.barH,
            child: Material(
              color: Colors.transparent,
              child: MinimizedWindowCard(
                title: widget.title?.trim().isNotEmpty == true
                    ? '#${widget.workItemId} · ${widget.title!.trim()}'
                    : 'Work Item #${widget.workItemId}',
                icon: Icons.workspaces_outline,
                accentColor: cs.primary,
                badge: 'DevOps',
                onRestore: _toggleMinimize,
                onClose: _close,
              ),
            ),
          ),
        ],
      );
    }

    final maxW = (screen.width - 24).clamp(_minW, double.infinity);
    final maxH = (screen.height - 24).clamp(_minH, double.infinity);
    final curW = _maximized
        ? screen.width - 16
        : (_winW ?? 1040).clamp(_minW, maxW);
    final curH = _maximized
        ? screen.height - 16
        : (_winH ?? 780).clamp(_minH, maxH);
    final curLeft = _maximized
        ? 8.0
        : _position.dx.clamp(
            0.0,
            (screen.width - 120).clamp(0.0, double.infinity),
          );
    final curTop = _maximized
        ? 8.0
        : _position.dy.clamp(
            0.0,
            (screen.height - 60).clamp(0.0, double.infinity),
          );

    return Stack(
      children: [
        AnimatedPositioned(
          duration: _anim,
          curve: Curves.easeOutCubic,
          left: curLeft,
          top: curTop,
          width: curW,
          height: curH,
          child: Material(
            color: Colors.transparent,
            child: Container(
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF1E1E22) : cs.surface,
                borderRadius: BorderRadius.circular(_maximized ? 10 : 14),
                border: Border.all(
                  color: cs.outlineVariant.withValues(
                    alpha: isDark ? 0.45 : 0.7,
                  ),
                  width: 1,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.65 : 0.22),
                    blurRadius: 36,
                    offset: const Offset(0, 14),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Barra de título arrastrable con Minimizar / Maximizar / Cerrar
                      GestureDetector(
                        onDoubleTap: () => _toggleMaximize(screen),
                        onPanUpdate: _maximized
                            ? null
                            : (d) {
                                setState(() {
                                  _anim = Duration.zero;
                                  _position += d.delta;
                                });
                              },
                        child: ConstellationHeader(
                          width: double.infinity,
                          height: 44,
                          onDark: isDark,
                          decoration: BoxDecoration(
                            color: isDark
                                ? const Color(0xFF26262B)
                                : const Color(0xFFF6F8FA),
                            border: Border(
                              bottom: BorderSide(
                                color: isDark
                                    ? const Color(0xFF333338)
                                    : cs.outlineVariant.withValues(alpha: 0.55),
                              ),
                            ),
                          ),
                          child: Row(
                            children: [
                              const SizedBox(width: 14),
                              Container(
                                width: 26,
                                height: 26,
                                decoration: BoxDecoration(
                                  color: cs.primary.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(7),
                                ),
                                child: Icon(
                                  Icons.workspaces_outline,
                                  size: 15,
                                  color: cs.primary,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Row(
                                  children: [
                                    Text(
                                      'Azure DevOps · Work Item #${widget.workItemId}',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: cs.onSurface,
                                      ),
                                    ),
                                    if (widget.title != null &&
                                        widget.title!.trim().isNotEmpty) ...[
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          '— ${widget.title!.trim()}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: cs.onSurfaceVariant,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              WindowButton.titleBar(
                                icon: Icons.minimize_rounded,
                                tooltip: 'Minimizar',
                                onTap: _toggleMinimize,
                              ),
                              WindowButton.titleBar(
                                icon: _maximized
                                    ? Icons.filter_none_rounded
                                    : Icons.crop_square_rounded,
                                tooltip: _maximized ? 'Restaurar' : 'Maximizar',
                                onTap: () => _toggleMaximize(screen),
                              ),
                              WindowButton.titleBar(
                                icon: Icons.close_rounded,
                                tooltip: 'Cerrar',
                                isClose: true,
                                onTap: _close,
                              ),
                            ],
                          ),
                        ),
                      ),
                      Expanded(
                        child: AzureDevOpsWorkItemPanel(
                          workItemId: widget.workItemId,
                          ticketDespliegueId: widget.ticketDespliegueId,
                          knownStates: widget.knownStates,
                          initialTabIndex: widget.initialTabIndex,
                          onMutated: widget.onMutated,
                          onOpenLocalTicket: widget.onOpenLocalTicket,
                          isExpandedWindow: true,
                        ),
                      ),
                    ],
                  ),
                  // Grip de redimensionamiento en la esquina inferior derecha
                  if (!_maximized)
                    Positioned(
                      right: 2,
                      bottom: 2,
                      child: MouseRegion(
                        cursor: SystemMouseCursors.resizeUpLeftDownRight,
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          onPointerMove: (e) {
                            setState(() {
                              _anim = Duration.zero;
                              _winW = ((_winW ?? curW) + e.delta.dx).clamp(
                                _minW,
                                maxW,
                              );
                              _winH = ((_winH ?? curH) + e.delta.dy).clamp(
                                _minH,
                                maxH,
                              );
                            });
                          },
                          child: SizedBox(
                            width: 18,
                            height: 18,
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
      ],
    );
  }
}

import 'package:flutter/material.dart';

import '../../models/deploy_ticket.dart';

/// Controlador opcional para abrir/cerrar [DeployTicketCardMenu] desde fuera
/// (por ejemplo, al hacer clic derecho sobre una fila o tarjeta).
class DeployTicketCardMenuController {
  Object? _owner;
  VoidCallback? _openAtTrigger;
  void Function(Offset globalPosition)? _openAtPosition;
  VoidCallback? _close;

  void show() => _openAtTrigger?.call();
  void showAt(Offset globalPosition) => _openAtPosition?.call(globalPosition);
  void hide() => _close?.call();

  void _attach({
    required Object owner,
    required VoidCallback openAtTrigger,
    required void Function(Offset globalPosition) openAtPosition,
    required VoidCallback close,
  }) {
    _owner = owner;
    _openAtTrigger = openAtTrigger;
    _openAtPosition = openAtPosition;
    _close = close;
  }

  void _detach(Object owner) {
    if (_owner != owner) return;
    _owner = null;
    _openAtTrigger = null;
    _openAtPosition = null;
    _close = null;
  }
}

/// Menú desplegable usando [OverlayPortal] para tarjetas de DeployTicket.
///
/// Dado que las ventanas flotantes de la app (`showFloatingWindow`) se montan
/// en un [OverlayEntry] propio, `PopupMenuButton` y `showMenu` insertan una ruta
/// en la base del Navigator que queda pintada **detrás** de la ventana flotante.
/// [OverlayPortal] garantiza que el menú se pinte por delante de la ventana flotante.
class DeployTicketCardMenu extends StatefulWidget {
  final DeployTicket ticket;
  final DeployTicketCardMenuController? menuController;
  final VoidCallback? onCreateHotfix;
  final VoidCallback onPushHotfix;
  final VoidCallback? onOpenRepository;
  final VoidCallback onExport;
  final VoidCallback? onRegeneratePublishExcel;
  final VoidCallback? onOpenPublishFolder;
  final bool hasLastPublish;
  final VoidCallback? onTransferDatabases;
  final VoidCallback onCreateFolder;
  final VoidCallback? onOpenRootDir;
  final VoidCallback onCopyIndex;
  final VoidCallback? onChangeWorkItemState;
  final VoidCallback? onCertifyWorkItem;
  final VoidCallback? onCommentWorkItem;
  final VoidCallback? onAnalyzeWorkItem;
  final VoidCallback? onUploadFilesToAzure;
  final VoidCallback? onSyncDevOps;
  final bool isSyncing;
  final VoidCallback? onDelete;
  final bool canDelete;
  final String? deleteDisabledReason;
  final VoidCallback? onTogglePin;
  final bool isPinned;
  final bool canPush;
  final bool hasRepository;
  final double iconSize;

  const DeployTicketCardMenu({
    super.key,
    required this.ticket,
    this.menuController,
    this.onCreateHotfix,
    required this.onPushHotfix,
    this.onOpenRepository,
    required this.onExport,
    this.onRegeneratePublishExcel,
    this.onOpenPublishFolder,
    this.hasLastPublish = false,
    this.onTransferDatabases,
    required this.onCreateFolder,
    this.onOpenRootDir,
    required this.onCopyIndex,
    this.onChangeWorkItemState,
    this.onCertifyWorkItem,
    this.onCommentWorkItem,
    this.onAnalyzeWorkItem,
    this.onUploadFilesToAzure,
    this.onSyncDevOps,
    this.isSyncing = false,
    this.onDelete,
    this.canDelete = true,
    this.deleteDisabledReason,
    this.onTogglePin,
    this.isPinned = false,
    this.canPush = true,
    this.hasRepository = false,
    this.iconSize = 16,
  });

  @override
  State<DeployTicketCardMenu> createState() => _DeployTicketCardMenuState();
}

class _DeployTicketCardMenuState extends State<DeployTicketCardMenu> {
  final _controller = OverlayPortalController();
  final _link = LayerLink();
  Offset? _contextMenuGlobalPos;

  @override
  void initState() {
    super.initState();
    _bindController(widget.menuController);
  }

  @override
  void didUpdateWidget(covariant DeployTicketCardMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.menuController != widget.menuController) {
      oldWidget.menuController?._detach(this);
      _bindController(widget.menuController);
    }
  }

  @override
  void dispose() {
    widget.menuController?._detach(this);
    super.dispose();
  }

  void _bindController(DeployTicketCardMenuController? ctrl) {
    ctrl?._attach(
      owner: this,
      openAtTrigger: _openAtTrigger,
      openAtPosition: _openAtPosition,
      close: _hideMenu,
    );
  }

  void _openAtTrigger() {
    if (!mounted) return;
    setState(() => _contextMenuGlobalPos = null);
    if (!_controller.isShowing) {
      _controller.show();
    }
  }

  void _openAtPosition(Offset globalPosition) {
    if (!mounted) return;
    setState(() => _contextMenuGlobalPos = globalPosition);
    if (!_controller.isShowing) {
      _controller.show();
    }
  }

  void _hideMenu() {
    if (_controller.isShowing) {
      _controller.hide();
    }
    if (_contextMenuGlobalPos != null && mounted) {
      setState(() => _contextMenuGlobalPos = null);
    }
  }

  void _toggleMenu() {
    if (_controller.isShowing) {
      _hideMenu();
    } else {
      _openAtTrigger();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final surfaceColor = isDark ? const Color(0xFF222630) : Colors.white;
    final borderColor = isDark
        ? const Color(0xFF383E4C)
        : const Color(0xFFDDE2EA);

    return CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _controller,
        overlayChildBuilder: (context) {
          final menuCard = Material(
            color: surfaceColor,
            elevation: 14,
            borderRadius: BorderRadius.circular(10),
            clipBehavior: Clip.antiAlias,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: borderColor, width: 0.9),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.5 : 0.18),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.onTogglePin != null) ...[
                    _MenuItem(
                      icon: widget.isPinned
                          ? Icons.push_pin_rounded
                          : Icons.push_pin_outlined,
                      iconColor: widget.isPinned
                          ? Colors.amber.shade700
                          : theme.colorScheme.onSurfaceVariant,
                      label: widget.isPinned
                          ? 'Desanclar ticket'
                          : 'Anclar ticket',
                      onTap: () {
                        _hideMenu();
                        widget.onTogglePin!();
                      },
                    ),
                    Divider(height: 10, thickness: 0.8, color: borderColor),
                  ],
                  if (widget.onChangeWorkItemState != null ||
                      widget.onCertifyWorkItem != null ||
                      widget.onCommentWorkItem != null ||
                      widget.onAnalyzeWorkItem != null ||
                      widget.onUploadFilesToAzure != null ||
                      widget.onSyncDevOps != null) ...[
                    const _SectionHeader(label: 'AZURE DEVOPS'),
                    if (widget.onAnalyzeWorkItem != null)
                      _MenuItem(
                        icon: Icons.auto_awesome_rounded,
                        iconColor: theme.colorScheme.primary,
                        label: 'Analizar Work Item con Copilot',
                        onTap: () {
                          _hideMenu();
                          widget.onAnalyzeWorkItem!();
                        },
                      ),
                    if (widget.onUploadFilesToAzure != null)
                      _MenuItem(
                        icon: Icons.cloud_upload_outlined,
                        iconColor: const Color(0xFF0078D4),
                        label: 'Subir archivos a Azure',
                        onTap: () {
                          _hideMenu();
                          widget.onUploadFilesToAzure!();
                        },
                      ),
                    if (widget.onChangeWorkItemState != null)
                      _MenuItem(
                        icon: Icons.published_with_changes_rounded,
                        iconColor: const Color(0xFF0078D4),
                        label: 'Cambiar estado Work Item',
                        onTap: () {
                          _hideMenu();
                          widget.onChangeWorkItemState!();
                        },
                      ),
                    if (widget.onCertifyWorkItem != null)
                      _MenuItem(
                        icon: Icons.verified_outlined,
                        iconColor: Colors.teal.shade400,
                        label: 'Certificación Work Item',
                        onTap: () {
                          _hideMenu();
                          widget.onCertifyWorkItem!();
                        },
                      ),
                    if (widget.onCommentWorkItem != null)
                      _MenuItem(
                        icon: Icons.forum_outlined,
                        iconColor: Colors.amber.shade700,
                        label: 'Comentarios Work Item',
                        onTap: () {
                          _hideMenu();
                          widget.onCommentWorkItem!();
                        },
                      ),
                    if (widget.onSyncDevOps != null)
                      _MenuItem(
                        icon: Icons.sync_rounded,
                        iconColor: const Color(0xFF0078D4),
                        label: widget.isSyncing
                            ? 'Sincronizando con DevOps...'
                            : 'Sincronizar con Azure DevOps',
                        enabled: !widget.isSyncing,
                        leadingWidget: widget.isSyncing
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : null,
                        onTap: () {
                          _hideMenu();
                          widget.onSyncDevOps!();
                        },
                      ),
                    Divider(height: 10, thickness: 0.8, color: borderColor),
                  ],
                  const _SectionHeader(label: 'GIT Y DESPLIEGUE'),
                  if (widget.onCreateHotfix != null)
                    _MenuItem(
                      icon: Icons.bolt_rounded,
                      iconColor: Colors.amber.shade700,
                      label: 'Crear / Enlazar Hotfix',
                      shortcut: 'Alt+H',
                      onTap: () {
                        _hideMenu();
                        widget.onCreateHotfix!();
                      },
                    ),
                  if (widget.canPush)
                    _MenuItem(
                      icon: Icons.rocket_launch_rounded,
                      iconColor: Colors.greenAccent.shade700,
                      label: 'Push Hotfix',
                      shortcut: 'Alt+P',
                      onTap: () {
                        _hideMenu();
                        widget.onPushHotfix();
                      },
                    )
                  else
                    _MenuItem(
                      icon: Icons.rocket_launch_outlined,
                      iconColor: isDark ? Colors.white38 : Colors.black38,
                      label: 'Push Hotfix (sin configurar)',
                      enabled: false,
                      onTap: () {},
                    ),
                  if (widget.onOpenRepository != null)
                    _MenuItem(
                      icon: Icons.public_rounded,
                      iconColor: widget.hasRepository
                          ? Colors.indigoAccent
                          : (isDark ? Colors.white38 : Colors.black38),
                      label: widget.hasRepository
                          ? 'Ir al repositorio Git'
                          : 'Ir al repositorio (sin configurar)',
                      enabled: widget.hasRepository,
                      onTap: () {
                        _hideMenu();
                        widget.onOpenRepository!();
                      },
                    ),
                  Divider(height: 10, thickness: 0.8, color: borderColor),
                  const _SectionHeader(label: 'PASE Y ARCHIVOS'),
                  _MenuItem(
                    icon: Icons.file_download_outlined,
                    iconColor: Colors.blueAccent,
                    label: 'Exportar Pase',
                    shortcut: 'Alt+E',
                    onTap: () {
                      _hideMenu();
                      widget.onExport();
                    },
                  ),
                  if (widget.onRegeneratePublishExcel != null)
                    _MenuItem(
                      icon: Icons.table_chart_outlined,
                      iconColor: widget.hasLastPublish
                          ? Colors.green.shade500
                          : (isDark ? Colors.white38 : Colors.black38),
                      label: widget.hasLastPublish
                          ? 'Regenerar Excel en publish/'
                          : 'Regenerar Excel en publish/ (sin publicación previa)',
                      enabled: widget.hasLastPublish,
                      onTap: () {
                        _hideMenu();
                        widget.onRegeneratePublishExcel!();
                      },
                    ),
                  if (widget.onOpenPublishFolder != null)
                    _MenuItem(
                      icon: Icons.folder_special_outlined,
                      iconColor: Colors.teal.shade400,
                      label: 'Abrir carpeta publish/',
                      onTap: () {
                        _hideMenu();
                        widget.onOpenPublishFolder!();
                      },
                    ),
                  if (widget.onTransferDatabases != null)
                    _MenuItem(
                      icon: Icons.swap_horiz_rounded,
                      iconColor: Colors.deepPurpleAccent,
                      label: 'Transferir a otras BD',
                      onTap: () {
                        _hideMenu();
                        widget.onTransferDatabases!();
                      },
                    ),
                  _MenuItem(
                    icon: Icons.create_new_folder_outlined,
                    iconColor: Colors.tealAccent.shade400,
                    label: 'Crear directorio y archivos',
                    shortcut: 'Alt+D',
                    onTap: () {
                      _hideMenu();
                      widget.onCreateFolder();
                    },
                  ),
                  if (widget.onOpenRootDir != null)
                    _MenuItem(
                      icon: Icons.folder_open_rounded,
                      iconColor: Colors.amber.shade400,
                      label: 'Abrir directorio raíz destino',
                      onTap: () {
                        _hideMenu();
                        widget.onOpenRootDir!();
                      },
                    ),
                  _MenuItem(
                    icon: Icons.copy_rounded,
                    iconColor: theme.colorScheme.onSurface.withValues(
                      alpha: 0.7,
                    ),
                    label: 'Copiar index.txt',
                    shortcut: 'Alt+C',
                    onTap: () {
                      _hideMenu();
                      widget.onCopyIndex();
                    },
                  ),
                  if (widget.onDelete != null) ...[
                    Divider(height: 10, thickness: 0.8, color: borderColor),
                    Tooltip(
                      message: widget.canDelete
                          ? 'Eliminar ticket'
                          : (widget.deleteDisabledReason ??
                                'Solo el creador (${widget.ticket.usuarioCrea}) puede eliminarlo'),
                      child: _MenuItem(
                        icon: Icons.delete_outline_rounded,
                        iconColor: widget.canDelete
                            ? Colors.redAccent
                            : Colors.grey.shade500,
                        label: 'Eliminar ticket',
                        labelColor: widget.canDelete ? Colors.redAccent : null,
                        enabled: widget.canDelete,
                        onTap: () {
                          _hideMenu();
                          widget.onDelete!();
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );

          final ctxPos = _contextMenuGlobalPos;
          const menuWidth = 236.0;
          Widget positionedMenu;
          if (ctxPos != null) {
            final screen = MediaQuery.sizeOf(context);
            final left = ctxPos.dx.clamp(
              8.0,
              (screen.width - menuWidth - 8.0).clamp(8.0, screen.width),
            );
            final top = ctxPos.dy.clamp(
              8.0,
              (screen.height - 340.0).clamp(8.0, screen.height),
            );
            positionedMenu = Positioned(
              left: left,
              top: top,
              width: menuWidth,
              child: menuCard,
            );
          } else {
            positionedMenu = Positioned(
              width: menuWidth,
              child: CompositedTransformFollower(
                link: _link,
                showWhenUnlinked: false,
                targetAnchor: Alignment.bottomRight,
                followerAnchor: Alignment.topRight,
                offset: const Offset(0, 4),
                child: menuCard,
              ),
            );
          }

          return Stack(
            children: [
              // Barrera transparente para cerrar al pulsar afuera
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTapDown: (_) => _hideMenu(),
                  onSecondaryTapDown: (_) => _hideMenu(),
                ),
              ),
              positionedMenu,
            ],
          );
        },
        child: IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: widget.isSyncing ? 'Sincronizando...' : 'Más acciones',
          icon: widget.isSyncing
              ? SizedBox(
                  width: widget.iconSize - 2,
                  height: widget.iconSize - 2,
                  child: const CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(Icons.more_vert_rounded, size: widget.iconSize),
          padding: EdgeInsets.zero,
          onPressed: _toggleMenu,
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String label;

  const _SectionHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 3),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.7,
          color: cs.onSurfaceVariant.withValues(alpha: 0.65),
        ),
      ),
    );
  }
}

class _MenuItem extends StatefulWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final Color? labelColor;
  final Widget? leadingWidget;
  final VoidCallback onTap;
  final bool enabled;
  final String? shortcut;

  const _MenuItem({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.onTap,
    this.labelColor,
    this.leadingWidget,
    this.enabled = true,
    this.shortcut,
  });

  @override
  State<_MenuItem> createState() => _MenuItemState();
}

class _MenuItemState extends State<_MenuItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isEnabled = widget.enabled;

    return MouseRegion(
      onEnter: (_) => isEnabled ? setState(() => _hovered = true) : null,
      onExit: (_) => isEnabled ? setState(() => _hovered = false) : null,
      cursor: isEnabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: isEnabled ? widget.onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          color: _hovered && isEnabled
              ? (isDark
                    ? Colors.white.withValues(alpha: 0.08)
                    : Colors.black.withValues(alpha: 0.05))
              : Colors.transparent,
          child: Row(
            children: [
              widget.leadingWidget ??
                  Icon(
                    widget.icon,
                    size: 16,
                    color: isEnabled
                        ? widget.iconColor
                        : (isDark ? Colors.white30 : Colors.black26),
                  ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.label,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: isEnabled
                        ? widget.labelColor
                        : (isDark ? Colors.white38 : Colors.black38),
                  ),
                ),
              ),
              if (widget.shortcut != null) ...[
                const SizedBox(width: 8),
                Text(
                  widget.shortcut!,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: isEnabled
                        ? (isDark ? Colors.white38 : Colors.black38)
                        : (isDark ? Colors.white24 : Colors.black12),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

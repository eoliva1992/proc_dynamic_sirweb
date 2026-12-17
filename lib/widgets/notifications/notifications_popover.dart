import 'package:flutter/material.dart';
import '../../models/app_notification.dart';
import '../../services/notification_service.dart';
import '../app_toast.dart';

/// Popover / Menú desplegable para ver y gestionar la campana de notificaciones.
class NotificationsMenuButton extends StatefulWidget {
  final Color? color;

  const NotificationsMenuButton({super.key, this.color});

  @override
  State<NotificationsMenuButton> createState() =>
      _NotificationsMenuButtonState();
}

class _NotificationsMenuButtonState extends State<NotificationsMenuButton> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final fg =
        theme.appBarTheme.iconTheme?.color ?? theme.colorScheme.onSurface;
    final baseColor = widget.color ?? fg.withValues(alpha: 0.7);

    return ValueListenableBuilder<int>(
      valueListenable: NotificationService.instance.unreadCount,
      builder: (context, unread, _) {
        return MenuAnchor(
          style: MenuStyle(
            padding: const WidgetStatePropertyAll(EdgeInsets.zero),
            elevation: const WidgetStatePropertyAll(8),
            shape: WidgetStatePropertyAll(
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
          menuChildren: [
            SizedBox(
              width: 360,
              height: 440,
              child: _NotificationsListContent(
                isDark: isDark,
                primary: primary,
              ),
            ),
          ],
          builder: (context, controller, child) {
            return Tooltip(
              message: unread > 0
                  ? 'Notificaciones ($unread nuevas)'
                  : 'Notificaciones',
              waitDuration: const Duration(milliseconds: 350),
              decoration: BoxDecoration(
                color: const Color(0xFF1E1E24),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.12),
                  width: 0.8,
                ),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x66000000),
                    blurRadius: 8,
                    offset: Offset(0, 3),
                  ),
                ],
              ),
              textStyle: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w400,
              ),
              child: MouseRegion(
                onEnter: (_) => setState(() => _isHovered = true),
                onExit: (_) => setState(() => _isHovered = false),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  curve: Curves.easeOut,
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: controller.isOpen
                        ? primary.withValues(alpha: 0.18)
                        : (_isHovered
                              ? fg.withValues(alpha: 0.10)
                              : Colors.transparent),
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color: controller.isOpen
                          ? primary.withValues(alpha: 0.40)
                          : (_isHovered
                                ? fg.withValues(alpha: 0.18)
                                : Colors.transparent),
                      width: 1,
                    ),
                  ),
                  child: InkWell(
                    onTap: () {
                      if (controller.isOpen) {
                        controller.close();
                      } else {
                        controller.open();
                      }
                    },
                    hoverColor: Colors.transparent,
                    splashColor: fg.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(7),
                    child: Center(
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Icon(
                            unread > 0
                                ? Icons.notifications_active_rounded
                                : Icons.notifications_none_rounded,
                            color: controller.isOpen
                                ? primary
                                : (_isHovered ? fg : baseColor),
                            size: 17,
                          ),
                          if (unread > 0)
                            Positioned(
                              right: -5,
                              top: -5,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                ),
                                constraints: const BoxConstraints(
                                  minWidth: 13,
                                  minHeight: 13,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.redAccent,
                                  borderRadius: BorderRadius.circular(7),
                                  border: Border.all(
                                    color:
                                        theme.appBarTheme.backgroundColor ??
                                        theme.colorScheme.surface,
                                    width: 1,
                                  ),
                                ),
                                child: Center(
                                  child: Text(
                                    unread > 99 ? '99+' : '$unread',
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontSize: 8.5,
                                      height: 1.2,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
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
            );
          },
        );
      },
    );
  }
}

enum _BulkDeleteAction { readOnly, all }

class _NotificationsListContent extends StatefulWidget {
  final bool isDark;
  final Color primary;

  const _NotificationsListContent({
    required this.isDark,
    required this.primary,
  });

  @override
  State<_NotificationsListContent> createState() =>
      _NotificationsListContentState();
}

class _NotificationsListContentState extends State<_NotificationsListContent> {
  bool _selectionMode = false;
  final Set<String> _selectedIds = <String>{};
  bool _isDeleting = false;

  void _enterSelectionMode() {
    if (_isDeleting) return;
    setState(() {
      _selectionMode = true;
      _selectedIds.clear();
    });
  }

  void _exitSelectionMode() {
    if (_isDeleting) return;
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  void _toggleSelected(String id) {
    if (_isDeleting) return;
    setState(() {
      if (!_selectedIds.remove(id)) {
        _selectedIds.add(id);
      }
    });
  }

  void _toggleSelectAll(List<AppNotification> items) {
    if (_isDeleting) return;
    final allIds = items.map((e) => e.id).toSet();
    final allSelected =
        allIds.isNotEmpty && allIds.every(_selectedIds.contains);
    setState(() {
      if (allSelected) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(allIds);
      }
    });
  }

  Future<bool> _confirmDeletion({
    required String title,
    required String content,
    required String confirmLabel,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(title, style: const TextStyle(fontSize: 15)),
          content: Text(content, style: const TextStyle(fontSize: 13)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Colors.redAccent,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(confirmLabel),
            ),
          ],
        );
      },
    );
    return confirmed == true;
  }

  Future<void> _handleBulkDelete({
    required bool soloLeidas,
    required List<AppNotification> items,
  }) async {
    if (_isDeleting) return;
    final affectedCount = soloLeidas
        ? items.where((n) => n.read || n.readAt != null).length
        : items.length;
    if (affectedCount == 0) return;

    final confirmed = await _confirmDeletion(
      title: soloLeidas
          ? 'Eliminar notificaciones leídas'
          : 'Eliminar todas las notificaciones',
      content: soloLeidas
          ? 'Se eliminarán permanentemente $affectedCount notificación(es) leída(s). Esta acción no se puede deshacer.'
          : 'Se eliminarán permanentemente todas las notificaciones ($affectedCount). Esta acción no se puede deshacer.',
      confirmLabel: soloLeidas ? 'Eliminar leídas' : 'Eliminar todas',
    );
    if (!confirmed || !mounted) return;

    setState(() => _isDeleting = true);
    try {
      final result = await NotificationService.instance
          .eliminarTodasNotificaciones(soloLeidas: soloLeidas);
      if (!mounted) return;

      if (result.success) {
        setState(() {
          _selectionMode = false;
          _selectedIds.clear();
        });
        AppToast.success(
          result.message.isNotEmpty
              ? result.message
              : '${result.cantidad} notificación(es) eliminada(s).',
        );
      } else {
        AppToast.error(
          result.error ?? 'No se pudieron eliminar las notificaciones.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isDeleting = false);
      }
    }
  }

  Future<void> _handleDeleteSelected(List<String> validSelectedIds) async {
    if (_isDeleting || validSelectedIds.isEmpty) return;

    final confirmed = await _confirmDeletion(
      title: 'Eliminar notificaciones seleccionadas',
      content:
          'Se eliminarán permanentemente ${validSelectedIds.length} notificación(es) seleccionada(s). Esta acción no se puede deshacer.',
      confirmLabel: 'Eliminar (${validSelectedIds.length})',
    );
    if (!confirmed || !mounted) return;

    setState(() => _isDeleting = true);
    try {
      final result = await NotificationService.instance
          .eliminarNotificacionesPorIds(ids: validSelectedIds);
      if (!mounted) return;

      if (result.success) {
        setState(() {
          _selectionMode = false;
          _selectedIds.clear();
        });
        AppToast.success(
          result.message.isNotEmpty
              ? result.message
              : '${result.cantidad} notificación(es) eliminada(s).',
        );
      } else {
        AppToast.error(
          result.error ??
              'No se pudieron eliminar las notificaciones seleccionadas.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isDeleting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDark;
    final primary = widget.primary;

    return ValueListenableBuilder<List<AppNotification>>(
      valueListenable: NotificationService.instance.notifications,
      builder: (context, items, _) {
        final itemIds = items.map((e) => e.id).toSet();
        final validSelectedIds = _selectedIds
            .where(itemIds.contains)
            .toList(growable: false);
        final hasReadItems = items.any((n) => n.read || n.readAt != null);
        final allSelected =
            items.isNotEmpty && validSelectedIds.length == items.length;
        final isSelectionActive = _selectionMode && items.isNotEmpty;

        return Column(
          children: [
            // Cabecera
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: isDark ? Colors.white10 : Colors.black12,
                  ),
                ),
              ),
              child: Row(
                children: [
                  const Icon(Icons.notifications_rounded, size: 16),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text(
                      'Notificaciones',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (_isDeleting)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6),
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else
                    ValueListenableBuilder<bool>(
                      valueListenable: NotificationService.instance.isLoading,
                      builder: (context, loading, _) {
                        if (loading) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 6),
                            child: SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          );
                        }
                        return IconButton(
                          tooltip: 'Recargar del servidor',
                          iconSize: 15,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 24,
                            minHeight: 24,
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: () => NotificationService.instance
                              .fetchAllRelevantNotifications(),
                          icon: const Icon(Icons.refresh_rounded),
                        );
                      },
                    ),
                  if (items.isNotEmpty && !isSelectionActive) ...[
                    const SizedBox(width: 4),
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: _isDeleting
                          ? null
                          : () => NotificationService.instance.markAllAsRead(),
                      child: const Text(
                        'Marcar leídas',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                    const SizedBox(width: 2),
                    IconButton(
                      tooltip: 'Seleccionar notificaciones',
                      iconSize: 15,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 24,
                        minHeight: 24,
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: _isDeleting ? null : _enterSelectionMode,
                      icon: const Icon(Icons.checklist_rounded),
                    ),
                    const SizedBox(width: 2),
                    PopupMenuButton<_BulkDeleteAction>(
                      enabled: !_isDeleting,
                      tooltip: 'Eliminar notificaciones',
                      padding: EdgeInsets.zero,
                      style: IconButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(24, 24),
                        fixedSize: const Size(24, 24),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      iconSize: 15,
                      icon: const Icon(Icons.delete_sweep_outlined),
                      onSelected: (action) {
                        switch (action) {
                          case _BulkDeleteAction.readOnly:
                            _handleBulkDelete(soloLeidas: true, items: items);
                            break;
                          case _BulkDeleteAction.all:
                            _handleBulkDelete(soloLeidas: false, items: items);
                            break;
                        }
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem<_BulkDeleteAction>(
                          value: _BulkDeleteAction.readOnly,
                          enabled: hasReadItems,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.mark_email_read_outlined,
                                size: 15,
                                color: hasReadItems ? null : Colors.grey,
                              ),
                              const SizedBox(width: 8),
                              const Flexible(
                                child: Text(
                                  'Eliminar solo leídas',
                                  style: TextStyle(fontSize: 12),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const PopupMenuItem<_BulkDeleteAction>(
                          value: _BulkDeleteAction.all,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.delete_forever_outlined,
                                size: 15,
                                color: Colors.redAccent,
                              ),
                              SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  'Eliminar todas',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.redAccent,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            // Barra de selección múltiple
            if (isSelectionActive)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: primary.withValues(alpha: isDark ? 0.14 : 0.08),
                  border: Border(
                    bottom: BorderSide(
                      color: isDark ? Colors.white10 : Colors.black12,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 20,
                      height: 20,
                      child: Checkbox(
                        value: allSelected,
                        tristate: false,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                        onChanged: _isDeleting
                            ? null
                            : (_) => _toggleSelectAll(items),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        validSelectedIds.isEmpty
                            ? 'Seleccionar todo'
                            : '${validSelectedIds.length} seleccionada(s)',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Flexible(
                      child: TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.redAccent,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 2,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: (validSelectedIds.isEmpty || _isDeleting)
                            ? null
                            : () => _handleDeleteSelected(validSelectedIds),
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 13,
                        ),
                        label: const Text(
                          'Eliminar seleccionadas',
                          style: TextStyle(fontSize: 10.5),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                    IconButton(
                      tooltip: 'Cancelar selección',
                      iconSize: 15,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 22,
                        minHeight: 22,
                      ),
                      visualDensity: VisualDensity.compact,
                      onPressed: _isDeleting ? null : _exitSelectionMode,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
            // Contenido / Lista
            Expanded(
              child: items.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.notifications_off_outlined,
                            size: 36,
                            color: isDark ? Colors.white24 : Colors.black26,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'No hay notificaciones',
                            style: TextStyle(
                              fontSize: 12,
                              color: isDark ? Colors.white38 : Colors.black45,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.separated(
                      primary: false,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: items.length,
                      separatorBuilder: (_, _) => Divider(
                        height: 1,
                        color: isDark ? Colors.white10 : Colors.black12,
                      ),
                      itemBuilder: (context, index) {
                        final notif = items[index];
                        final isSelected = _selectedIds.contains(notif.id);
                        return _buildNotificationTile(
                          context,
                          notif,
                          selectionMode: isSelectionActive,
                          isSelected: isSelected,
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildNotificationTile(
    BuildContext context,
    AppNotification notif, {
    required bool selectionMode,
    required bool isSelected,
  }) {
    final isDark = widget.isDark;
    final primary = widget.primary;
    final noteId = notif.data?['noteId']?.toString();
    final workItemId = NotificationService.extractWorkItemId(notif);
    final ticketId = NotificationService.extractTicketId(notif);
    final isAuthConfig = NotificationService.isAuthConfigurationNotification(
      notif,
    );
    final iconData = switch (notif.kind) {
      AppNotificationKind.success => Icons.check_circle_rounded,
      AppNotificationKind.warning => Icons.warning_rounded,
      AppNotificationKind.error => Icons.error_rounded,
      AppNotificationKind.azureDevOps => Icons.cloud_sync_rounded,
      AppNotificationKind.auth => Icons.vpn_key_rounded,
      AppNotificationKind.info => Icons.info_rounded,
    };
    final iconColor = switch (notif.kind) {
      AppNotificationKind.success => Colors.green,
      AppNotificationKind.warning => Colors.orange,
      AppNotificationKind.error => Colors.redAccent,
      AppNotificationKind.azureDevOps => const Color(0xFF0078D4),
      AppNotificationKind.auth => Colors.amber.shade700,
      AppNotificationKind.info => Colors.blueAccent,
    };

    return InkWell(
      onTap: () {
        if (selectionMode) {
          _toggleSelected(notif.id);
          return;
        }
        NotificationService.instance.markAsRead(notif.id, grupo: notif.group);
        if (isAuthConfig) {
          NotificationService.instance.onAuthRenewalRequested?.call(notif);
        } else if (notif.kind == AppNotificationKind.azureDevOps &&
            workItemId != null) {
          NotificationService.instance.onOpenAzureDevOpsWorkItemRequested?.call(
            workItemId,
            ticketId,
          );
        } else if (noteId != null && noteId.isNotEmpty) {
          NotificationService.instance.onOpenNoteRequested?.call(noteId);
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        color: isSelected
            ? primary.withValues(alpha: isDark ? 0.18 : 0.10)
            : (notif.read
                  ? Colors.transparent
                  : (isDark
                        ? Colors.blue.withValues(alpha: 0.08)
                        : Colors.blue.withValues(alpha: 0.05))),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (selectionMode) ...[
              Padding(
                padding: const EdgeInsets.only(top: 1, right: 8),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: Checkbox(
                    value: isSelected,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    onChanged: _isDeleting
                        ? null
                        : (_) => _toggleSelected(notif.id),
                  ),
                ),
              ),
            ],
            Icon(iconData, size: 16, color: iconColor),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          notif.title,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: notif.read
                                ? FontWeight.w500
                                : FontWeight.bold,
                          ),
                        ),
                      ),
                      Text(
                        _formatTime(notif.timestamp),
                        style: TextStyle(
                          fontSize: 10,
                          color: isDark ? Colors.white38 : Colors.black38,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    notif.message,
                    style: TextStyle(
                      fontSize: 11,
                      color: isDark ? Colors.white70 : Colors.black87,
                    ),
                  ),
                  if (isAuthConfig) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Toca para configurar credencial de Azure DevOps →',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: Colors.amber.shade700,
                      ),
                    ),
                  ] else if (notif.kind == AppNotificationKind.azureDevOps &&
                      workItemId != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Toca para ver Work Item #$workItemId →',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF0078D4),
                      ),
                    ),
                  ] else if (noteId != null && noteId.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Toca para abrir la nota →',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: primary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (!selectionMode) ...[
              const SizedBox(width: 4),
              // Botón eliminar notificación
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 14),
                color: isDark ? Colors.white30 : Colors.black26,
                hoverColor: Colors.red.withValues(alpha: 0.1),
                tooltip: 'Eliminar notificación',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
                onPressed: _isDeleting
                    ? null
                    : () {
                        NotificationService.instance.deleteNotification(
                          notif.id,
                          grupo: notif.group,
                        );
                      },
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _formatTime(DateTime dt) {
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) return 'ahora';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    return '${dt.day}/${dt.month}';
  }
}

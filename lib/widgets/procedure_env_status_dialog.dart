import 'dart:async';

import 'package:flutter/material.dart';

import '../models/procedimiento.dart';
import '../providers/procedimientos_provider.dart';
import '../services/sirweb_service.dart';
import 'ambiente_selector.dart';
import 'app_toast.dart';
import 'constellation_background.dart';
import 'floating_window.dart' show showFloatingDialog;

typedef FetchProcedimientoFn =
    Future<Procedimiento> Function(String cdProcedimiento, {String? ambiente});

typedef ToggleProcedimientoFn =
    Future<void> Function({
      required String cdProcedimiento,
      required String cdUsuario,
      String? ambiente,
    });

typedef EnvStatusChangedCallback = void Function(String ambiente, bool activo);

/// Abre el diálogo modal que muestra el estado de [cdProcedimiento] en todos
/// los ambientes configurados y permite activar/desactivar cada uno.
Future<void> showProcedureEnvStatusDialog(
  BuildContext context, {
  required String cdProcedimiento,
  String? initialAmbiente,
  EnvStatusChangedCallback? onStatusChanged,
  FetchProcedimientoFn? fetchProcedimiento,
  ToggleProcedimientoFn? activateProcedimiento,
  ToggleProcedimientoFn? deactivateProcedimiento,
}) {
  return showFloatingDialog<void>(
    context,
    (ctx, close) => ProcedureEnvStatusDialog(
      cdProcedimiento: cdProcedimiento,
      initialAmbiente: initialAmbiente,
      onStatusChanged: onStatusChanged,
      onClose: () => close(),
      fetchProcedimiento: fetchProcedimiento,
      activateProcedimiento: activateProcedimiento,
      deactivateProcedimiento: deactivateProcedimiento,
    ),
  );
}

enum _EnvLoadState { loading, loaded, notFound, error }

class _EnvEntry {
  final String ambiente;
  _EnvLoadState state = _EnvLoadState.loading;
  Procedimiento? procedimiento;
  String? errorMessage;
  bool toggling = false;

  _EnvEntry({required this.ambiente});
}

class ProcedureEnvStatusDialog extends StatefulWidget {
  final String cdProcedimiento;
  final String? initialAmbiente;
  final EnvStatusChangedCallback? onStatusChanged;
  final VoidCallback onClose;
  final FetchProcedimientoFn? fetchProcedimiento;
  final ToggleProcedimientoFn? activateProcedimiento;
  final ToggleProcedimientoFn? deactivateProcedimiento;

  const ProcedureEnvStatusDialog({
    super.key,
    required this.cdProcedimiento,
    this.initialAmbiente,
    this.onStatusChanged,
    required this.onClose,
    this.fetchProcedimiento,
    this.activateProcedimiento,
    this.deactivateProcedimiento,
  });

  @override
  State<ProcedureEnvStatusDialog> createState() =>
      _ProcedureEnvStatusDialogState();
}

class _ProcedureEnvStatusDialogState extends State<ProcedureEnvStatusDialog> {
  late final Map<String, _EnvEntry> _entries;

  FetchProcedimientoFn get _fetch =>
      widget.fetchProcedimiento ?? SirwebService().obtenerProcedimiento;

  ToggleProcedimientoFn get _activate =>
      widget.activateProcedimiento ?? SirwebService().activarProcedimiento;

  ToggleProcedimientoFn get _deactivate =>
      widget.deactivateProcedimiento ?? SirwebService().desactivarProcedimiento;

  @override
  void initState() {
    super.initState();
    _entries = {
      for (final amb in AmbienteSelector.ambientes)
        amb: _EnvEntry(ambiente: amb),
    };
    unawaited(_loadAll());
  }

  Future<void> _loadAll() async {
    await Future.wait(AmbienteSelector.ambientes.map(_loadAmbiente));
  }

  bool _isNotFoundError(Object e) {
    if (e is SirwebConnectionException) return false;
    final msg = e.toString().toLowerCase();
    return msg.contains('no encontrado') ||
        msg.contains('not found') ||
        msg.contains('no existe') ||
        msg.contains('no data found') ||
        msg.contains('ora-01403');
  }

  Future<void> _loadAmbiente(String ambiente) async {
    final entry = _entries[ambiente]!;
    if (mounted) {
      setState(() {
        entry.state = _EnvLoadState.loading;
        entry.errorMessage = null;
      });
    }
    try {
      final proc = await _fetch(widget.cdProcedimiento, ambiente: ambiente);
      if (!mounted) return;
      setState(() {
        entry.procedimiento = proc;
        entry.state = _EnvLoadState.loaded;
        entry.errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (_isNotFoundError(e)) {
          entry.state = _EnvLoadState.notFound;
          entry.procedimiento = null;
          entry.errorMessage = null;
        } else {
          entry.state = _EnvLoadState.error;
          entry.errorMessage = e.toString().replaceFirst('Exception: ', '');
        }
      });
    }
  }

  Future<bool> _ensureUsuario() async {
    if (procedimientosProvider.cdUsuario.trim().isNotEmpty) return true;
    final controller = TextEditingController();
    final savedUser = await showFloatingDialog<String>(
      context,
      (ctx, close) => _PromptUsuarioDialog(
        controller: controller,
        onCancel: () => close(null),
        onConfirm: (val) => close(val),
      ),
    );
    controller.dispose();
    if (savedUser == null || savedUser.trim().isEmpty) return false;
    procedimientosProvider.setCdUsuario(savedUser.trim());
    return true;
  }

  Future<void> _toggleAmbiente(_EnvEntry entry) async {
    final proc = entry.procedimiento;
    if (proc == null || entry.toggling) return;

    if (!await _ensureUsuario() || !mounted) return;

    final newStatus = !proc.activo;
    final confirmed = await showFloatingDialog<bool>(
      context,
      (ctx, close) => _ConfirmToggleDialog(
        cdProcedimiento: widget.cdProcedimiento,
        ambiente: entry.ambiente,
        activate: newStatus,
        onCancel: () => close(false),
        onConfirm: () => close(true),
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => entry.toggling = true);
    try {
      final user = procedimientosProvider.cdUsuario;
      if (newStatus) {
        await _activate(
          cdProcedimiento: widget.cdProcedimiento,
          cdUsuario: user,
          ambiente: entry.ambiente,
        );
      } else {
        await _deactivate(
          cdProcedimiento: widget.cdProcedimiento,
          cdUsuario: user,
          ambiente: entry.ambiente,
        );
      }
      if (!mounted) return;
      setState(() {
        entry.procedimiento = proc.copyWith(
          stProcedimiento: newStatus ? '1' : '0',
          cdUsuario: user,
        );
      });
      widget.onStatusChanged?.call(entry.ambiente, newStatus);
      AppToast.success(
        '${widget.cdProcedimiento} ${newStatus ? 'activado' : 'desactivado'} en ${entry.ambiente}',
        duration: const Duration(seconds: 2),
      );
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => entry.toggling = false);
    }
  }

  String _relativeDate(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    final dt = DateTime.tryParse(raw);
    if (dt == null) return raw;
    final diff = DateTime.now().difference(dt);
    if (diff.inDays == 0) return 'hoy';
    if (diff.inDays == 1) return 'ayer';
    if (diff.inDays < 7) return 'hace ${diff.inDays} d';
    if (diff.inDays < 30) return 'hace ${(diff.inDays / 7).floor()} sem.';
    if (diff.inDays < 365) return 'hace ${(diff.inDays / 30).floor()} m.';
    return 'hace ${(diff.inDays / 365).floor()} a.';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final anyLoading = _entries.values.any(
      (e) => e.state == _EnvLoadState.loading,
    );
    final activeCount = _entries.values
        .where(
          (e) =>
              e.state == _EnvLoadState.loaded &&
              (e.procedimiento?.activo ?? false),
        )
        .length;
    final loadedCount = _entries.values
        .where((e) => e.state == _EnvLoadState.loaded)
        .length;

    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 560,
          constraints: const BoxConstraints(maxHeight: 620),
          margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          decoration: BoxDecoration(
            color: isDark ? cs.surfaceContainerHigh : cs.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
              width: 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.14),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstellationHeader(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 12, 10, 14),
                onDark: true,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                ),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      cs.primary,
                      Color.lerp(
                            cs.primary,
                            isDark ? Colors.black : const Color(0xFF003D73),
                            0.38,
                          ) ??
                          cs.primary,
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.35),
                          width: 1.5,
                        ),
                      ),
                      child: const Icon(
                        Icons.dns_outlined,
                        size: 22,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Estado en todos los ambientes',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.2,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.cdProcedimiento,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.9),
                              fontSize: 12,
                              fontFamily: 'Consolas',
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!anyLoading)
                      Container(
                        margin: const EdgeInsets.only(right: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.28),
                            width: 0.8,
                          ),
                        ),
                        child: Text(
                          '$activeCount/$loadedCount activos',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      color: Colors.white70,
                      tooltip: 'Cerrar',
                      splashRadius: 18,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                      onPressed: widget.onClose,
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
                  itemCount: AmbienteSelector.ambientes.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, index) {
                    final amb = AmbienteSelector.ambientes[index];
                    final entry = _entries[amb]!;
                    return _buildAmbienteRow(
                      entry,
                      cs,
                      isDark,
                      isCurrent: amb == widget.initialAmbiente,
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
                child: Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: anyLoading ? null : () => unawaited(_loadAll()),
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('Refrescar'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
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
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: widget.onClose,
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
                      child: const Text(
                        'Cerrar',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAmbienteRow(
    _EnvEntry entry,
    ColorScheme cs,
    bool isDark, {
    required bool isCurrent,
  }) {
    final ambColor = AmbienteSelector.colorForAmbiente(entry.ambiente);
    final ambIcon = AmbienteSelector.iconForAmbiente(entry.ambiente);
    final proc = entry.procedimiento;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
            : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isCurrent
              ? ambColor.withValues(alpha: 0.65)
              : cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
          width: isCurrent ? 1.3 : 1.0,
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: ambColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: ambColor.withValues(alpha: 0.4),
                width: 0.8,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(ambIcon, size: 13, color: ambColor),
                const SizedBox(width: 5),
                SizedBox(
                  width: 54,
                  child: Text(
                    entry.ambiente,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: ambColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: switch (entry.state) {
              _EnvLoadState.loading => Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: cs.primary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Consultando…',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
              _EnvLoadState.notFound => Text(
                'No existe en este ambiente',
                style: TextStyle(
                  fontSize: 12,
                  fontStyle: FontStyle.italic,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
              _EnvLoadState.error => Row(
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 15,
                    color: Colors.red.shade400,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      entry.errorMessage ?? 'Error al consultar',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Colors.red.shade400,
                      ),
                    ),
                  ),
                ],
              ),
              _EnvLoadState.loaded => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _StatusPill(activo: proc!.activo),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF569CD6).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: const Color(0xFF569CD6).withValues(alpha: 0.35),
                            width: 0.6,
                          ),
                        ),
                        child: Text(
                          'v${proc.version}',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontFamily: 'Consolas',
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? const Color(0xFF569CD6)
                                : const Color(0xFF1565C0),
                          ),
                        ),
                      ),
                      if (isCurrent) ...[
                        const SizedBox(width: 6),
                        Text(
                          'Actual',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: ambColor,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if ((proc.cdUsuario?.isNotEmpty ?? false) ||
                      (proc.feModificacion?.isNotEmpty ?? false)) ...[
                    const SizedBox(height: 3),
                    Text(
                      [
                        if (proc.cdUsuario != null && proc.cdUsuario!.isNotEmpty)
                          proc.cdUsuario!,
                        if (proc.feModificacion != null &&
                            proc.feModificacion!.isNotEmpty)
                          _relativeDate(proc.feModificacion),
                      ].join(' · '),
                      style: TextStyle(
                        fontSize: 11,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                      ),
                    ),
                  ],
                ],
              ),
            },
          ),
          const SizedBox(width: 8),
          if (entry.state == _EnvLoadState.error)
            Tooltip(
              message: 'Reintentar',
              child: IconButton(
                icon: const Icon(Icons.refresh_rounded, size: 17),
                color: cs.primary,
                onPressed: () => unawaited(_loadAmbiente(entry.ambiente)),
              ),
            )
          else if (entry.state == _EnvLoadState.loaded)
            entry.toggling
                ? const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 10),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 1.8),
                    ),
                  )
                : Tooltip(
                    message: proc!.activo
                        ? 'Activo — clic para desactivar en ${entry.ambiente}'
                        : 'Inactivo — clic para activar en ${entry.ambiente}',
                    child: SizedBox(
                      height: 24,
                      width: 42,
                      child: FittedBox(
                        fit: BoxFit.contain,
                        child: Switch(
                          value: proc.activo,
                          onChanged: (_) => unawaited(_toggleAmbiente(entry)),
                          thumbColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.selected)
                                ? Colors.green.shade400
                                : Colors.red.shade400,
                          ),
                          trackColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.selected)
                                ? Colors.green.shade700.withValues(alpha: 0.4)
                                : Colors.red.shade700.withValues(alpha: 0.4),
                          ),
                          trackOutlineColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.selected)
                                ? Colors.green.shade700
                                : Colors.red.shade700,
                          ),
                        ),
                      ),
                    ),
                  ),
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final bool activo;
  const _StatusPill({required this.activo});

  @override
  Widget build(BuildContext context) {
    final color = activo ? Colors.green.shade500 : Colors.red.shade400;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.45), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(shape: BoxShape.circle, color: color),
          ),
          const SizedBox(width: 5),
          Text(
            activo ? 'Activo' : 'Inactivo',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _ConfirmToggleDialog extends StatelessWidget {
  final String cdProcedimiento;
  final String ambiente;
  final bool activate;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;

  const _ConfirmToggleDialog({
    required this.cdProcedimiento,
    required this.ambiente,
    required this.activate,
    required this.onCancel,
    required this.onConfirm,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final actionColor = activate ? Colors.green.shade700 : Colors.red.shade700;

    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 400,
          margin: const EdgeInsets.symmetric(horizontal: 24),
          decoration: BoxDecoration(
            color: isDark ? cs.surfaceContainerHigh : cs.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.15),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstellationHeader(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
                onDark: true,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                ),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      actionColor,
                      Color.lerp(actionColor, Colors.black, 0.35) ??
                          actionColor,
                    ],
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      activate
                          ? Icons.check_circle_outline_rounded
                          : Icons.pause_circle_outline_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        activate
                            ? 'Activar procedimiento'
                            : 'Desactivar procedimiento',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      color: Colors.white70,
                      onPressed: onCancel,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                child: Text(
                  '¿Desea ${activate ? 'activar' : 'desactivar'} '
                  '$cdProcedimiento en $ambiente?',
                  style: TextStyle(fontSize: 13.5, color: cs.onSurface),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: onCancel,
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        child: const Text('Cancelar'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: onConfirm,
                        style: FilledButton.styleFrom(
                          backgroundColor: actionColor,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        child: Text(activate ? 'Activar' : 'Desactivar'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PromptUsuarioDialog extends StatelessWidget {
  final TextEditingController controller;
  final VoidCallback onCancel;
  final ValueChanged<String> onConfirm;

  const _PromptUsuarioDialog({
    required this.controller,
    required this.onCancel,
    required this.onConfirm,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 400,
          margin: const EdgeInsets.symmetric(horizontal: 24),
          decoration: BoxDecoration(
            color: isDark ? cs.surfaceContainerHigh : cs.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.15),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstellationHeader(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
                onDark: true,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                ),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      cs.primary,
                      Color.lerp(
                            cs.primary,
                            isDark ? Colors.black : const Color(0xFF003D73),
                            0.38,
                          ) ??
                          cs.primary,
                    ],
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.badge_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Identificación de Usuario',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      color: Colors.white70,
                      onPressed: onCancel,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Ingresá tu código de usuario para activar o desactivar procedimientos.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: controller,
                      autofocus: true,
                      textCapitalization: TextCapitalization.characters,
                      onSubmitted: onConfirm,
                      decoration: InputDecoration(
                        hintText: 'Ej: EOLIVA',
                        prefixIcon: Icon(
                          Icons.badge_outlined,
                          size: 18,
                          color: cs.primary,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: onCancel,
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        child: const Text('Cancelar'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => onConfirm(controller.text),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        child: const Text('Continuar'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

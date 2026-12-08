import 'package:flutter/material.dart';

import '../../models/mesa_ayuda_closure_info.dart';
import '../app_toast.dart';
import '../floating_window.dart' show showFloatingWindowResult;
import 'azure_devops_quick_action_dialogs.dart'
    show QuickActionFloatingWindowShell;
import 'devops_markdown_view.dart';

/// Acción seleccionada por el usuario en el diálogo opcional de cierre técnico
/// de Mesa de Ayuda.
enum MesaAyudaClosureAction {
  /// Guardar los datos en `System Info` y continuar el flujo (p. ej. cambiar estado).
  saveAndContinue,

  /// Omitir este registro opcional y continuar el flujo sin modificar `System Info`.
  skip,

  /// Cancelar la operación completa (no cambia estado ni modifica `System Info`).
  cancel,
}

/// Resultado devuelto por [showMesaAyudaClosureDialog].
class MesaAyudaClosureDialogResult {
  final MesaAyudaClosureAction action;
  final MesaAyudaClosureData? data;

  const MesaAyudaClosureDialogResult._({required this.action, this.data});

  const MesaAyudaClosureDialogResult.save(MesaAyudaClosureData data)
    : this._(action: MesaAyudaClosureAction.saveAndContinue, data: data);

  const MesaAyudaClosureDialogResult.skip()
    : this._(action: MesaAyudaClosureAction.skip);

  const MesaAyudaClosureDialogResult.cancel()
    : this._(action: MesaAyudaClosureAction.cancel);

  bool get shouldSave =>
      action == MesaAyudaClosureAction.saveAndContinue && data != null;
  bool get shouldSkip => action == MesaAyudaClosureAction.skip;
  bool get isCancelled => action == MesaAyudaClosureAction.cancel;
}

/// Abre una ventana flotante opcional para completar el detalle técnico en
/// `System Info` de un Work Item de tipo **Mesa de Ayuda**.
///
/// - Si [isTransitioningState] es `true`, el usuario puede **Guardar y continuar**,
///   **Omitir y cambiar estado** o **Cancelar** (abortando el cambio de estado).
/// - Si [isTransitioningState] es `false` (ticket ya cerrado sin el bloque),
///   el usuario puede **Guardar en System Info** u **Omitir por ahora**.
Future<MesaAyudaClosureDialogResult?> showMesaAyudaClosureDialog(
  BuildContext context, {
  required int workItemId,
  String? workItemTitle,
  String? targetState,
  String? existingSystemInfo,
  String systemInfoFieldLabel = 'System Info',
  bool isTransitioningState = true,
}) {
  return showFloatingWindowResult<MesaAyudaClosureDialogResult>(
    context,
    (ctx, close) => _MesaAyudaClosureDialog(
      workItemId: workItemId,
      workItemTitle: workItemTitle,
      targetState: targetState,
      existingSystemInfo: existingSystemInfo,
      systemInfoFieldLabel: systemInfoFieldLabel,
      isTransitioningState: isTransitioningState,
      onClose: close,
    ),
  );
}

class _MesaAyudaClosureDialog extends StatefulWidget {
  final int workItemId;
  final String? workItemTitle;
  final String? targetState;
  final String? existingSystemInfo;
  final String systemInfoFieldLabel;
  final bool isTransitioningState;
  final void Function([MesaAyudaClosureDialogResult? result]) onClose;

  const _MesaAyudaClosureDialog({
    required this.workItemId,
    this.workItemTitle,
    this.targetState,
    this.existingSystemInfo,
    this.systemInfoFieldLabel = 'System Info',
    this.isTransitioningState = true,
    required this.onClose,
  });

  @override
  State<_MesaAyudaClosureDialog> createState() =>
      _MesaAyudaClosureDialogState();
}

class _MesaAyudaClosureDialogState extends State<_MesaAyudaClosureDialog> {
  final TextEditingController _causaCtrl = TextEditingController();
  final TextEditingController _solucionCtrl = TextEditingController();

  String? _tipoSolucion; // 'Temporal' | 'Definitivo'
  String? _seTocaronObjetos; // 'Si' | 'No'
  String? _cambioEnBd; // 'Si' | 'No'
  bool _showPreview = false;

  @override
  void dispose() {
    _causaCtrl.dispose();
    _solucionCtrl.dispose();
    super.dispose();
  }

  MesaAyudaClosureData get _currentData => MesaAyudaClosureData(
    causaTecnica: _causaCtrl.text,
    solucionTecnica: _solucionCtrl.text,
    tipoSolucion: _tipoSolucion,
    seTocaronObjetos: _seTocaronObjetos,
    cambioEnBd: _cambioEnBd,
  );

  void _handleSave() {
    final data = _currentData;
    if (!data.hasAnyValue) {
      AppToast.warning(
        'Completa al menos un campo o elige "Omitir" para continuar sin agregar detalle.',
      );
      return;
    }
    widget.onClose(MesaAyudaClosureDialogResult.save(data));
  }

  void _handleSkip() {
    widget.onClose(const MesaAyudaClosureDialogResult.skip());
  }

  void _handleCancel() {
    widget.onClose(const MesaAyudaClosureDialogResult.cancel());
  }

  InputDecoration _fieldDecoration(
    BuildContext context, {
    required String label,
    required String hint,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    return InputDecoration(
      labelText: label,
      hintText: hint,
      alignLabelWithHint: true,
      isDense: true,
      filled: true,
      fillColor: isDark
          ? cs.surfaceContainerHighest.withValues(alpha: 0.4)
          : cs.surfaceContainerLowest,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: cs.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(
          color: cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.7),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: cs.primary, width: 1.6),
      ),
    );
  }

  Widget _buildOptionSelector(
    BuildContext context, {
    required String title,
    required String? selectedValue,
    required List<({String value, String label, IconData icon})> options,
    required ValueChanged<String?> onChanged,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerHighest.withValues(alpha: 0.24)
            : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: isDark ? 0.42 : 0.65),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 12.2,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Wrap(
            spacing: 6,
            children: options.map((opt) {
              final isSelected = selectedValue == opt.value;
              return ChoiceChip(
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      opt.icon,
                      size: 14,
                      color: isSelected ? cs.onPrimary : cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      opt.label,
                      style: TextStyle(
                        fontSize: 11.8,
                        fontWeight: FontWeight.w600,
                        color: isSelected ? cs.onPrimary : cs.onSurface,
                      ),
                    ),
                  ],
                ),
                selected: isSelected,
                showCheckmark: false,
                selectedColor: cs.primary,
                backgroundColor: isDark
                    ? cs.surfaceContainerHigh
                    : cs.surfaceContainerLow,
                side: BorderSide(
                  color: isSelected
                      ? cs.primary
                      : cs.outlineVariant.withValues(alpha: 0.5),
                ),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onSelected: (selected) {
                  onChanged(selected ? opt.value : null);
                },
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final hasExisting = (widget.existingSystemInfo ?? '').trim().isNotEmpty;
    final data = _currentData;

    final subtitleParts = <String>[
      'WI #${widget.workItemId}',
      if ((widget.targetState ?? '').trim().isNotEmpty)
        widget.isTransitioningState
            ? 'Destino: ${widget.targetState!.trim()}'
            : 'Estado: ${widget.targetState!.trim()}',
      'Opcional',
    ];

    return QuickActionFloatingWindowShell(
      title: 'Cierre técnico · Mesa de Ayuda',
      subtitle: subtitleParts.join(' · '),
      minimizedTitle: 'Cierre #${widget.workItemId}',
      minimizedBadge: widget.targetState?.trim().isNotEmpty == true
          ? widget.targetState!.trim()
          : 'Opcional',
      icon: Icons.support_agent_rounded,
      accentColor: const Color(0xFF0078D4),
      initialWidth: 610,
      initialHeight: 615,
      minWidth: 460,
      minHeight: 460,
      onClose: _handleCancel,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if ((widget.workItemTitle ?? '').trim().isNotEmpty) ...[
                    Text(
                      widget.workItemTitle!.trim(),
                      style: TextStyle(
                        fontSize: 13.2,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 10),
                  ],
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: isDark ? 0.14 : 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: cs.primary.withValues(
                          alpha: isDark ? 0.35 : 0.25,
                        ),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          size: 16,
                          color: cs.primary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            hasExisting
                                ? 'Este registro es opcional. Se anexará debajo del contenido actual en ${widget.systemInfoFieldLabel} sin borrar lo existente.'
                                : 'Este registro es opcional. Los campos que completes se guardarán en ${widget.systemInfoFieldLabel}.',
                            style: TextStyle(
                              fontSize: 11.8,
                              height: 1.3,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _causaCtrl,
                    maxLines: 3,
                    minLines: 2,
                    onChanged: (_) => setState(() {}),
                    decoration: _fieldDecoration(
                      context,
                      label: 'Causa técnica (opcional)',
                      hint:
                          'Describe el detalle de la causa técnica encontrada...',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _solucionCtrl,
                    maxLines: 3,
                    minLines: 2,
                    onChanged: (_) => setState(() {}),
                    decoration: _fieldDecoration(
                      context,
                      label: 'Solución técnica (opcional)',
                      hint: 'Describe el detalle de la solución aplicada...',
                    ),
                  ),
                  const SizedBox(height: 12),
                  _buildOptionSelector(
                    context,
                    title: 'Si es temporal o definitivo',
                    selectedValue: _tipoSolucion,
                    options: const [
                      (
                        value: 'Temporal',
                        label: 'Temporal',
                        icon: Icons.schedule_rounded,
                      ),
                      (
                        value: 'Definitivo',
                        label: 'Definitivo',
                        icon: Icons.verified_rounded,
                      ),
                    ],
                    onChanged: (v) => setState(() => _tipoSolucion = v),
                  ),
                  const SizedBox(height: 8),
                  _buildOptionSelector(
                    context,
                    title: '¿Se tocaron algunos objetos?',
                    selectedValue: _seTocaronObjetos,
                    options: const [
                      (
                        value: 'Si',
                        label: 'Sí',
                        icon: Icons.check_circle_outline,
                      ),
                      (value: 'No', label: 'No', icon: Icons.cancel_outlined),
                    ],
                    onChanged: (v) => setState(() => _seTocaronObjetos = v),
                  ),
                  const SizedBox(height: 8),
                  _buildOptionSelector(
                    context,
                    title: 'Algún cambio en BD',
                    selectedValue: _cambioEnBd,
                    options: const [
                      (value: 'Si', label: 'Sí', icon: Icons.storage_rounded),
                      (value: 'No', label: 'No', icon: Icons.block_rounded),
                    ],
                    onChanged: (v) => setState(() => _cambioEnBd = v),
                  ),
                  const SizedBox(height: 12),
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => setState(() => _showPreview = !_showPreview),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 4,
                        horizontal: 2,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _showPreview
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            size: 18,
                            color: cs.primary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Vista previa del texto para ${widget.systemInfoFieldLabel}',
                            style: TextStyle(
                              fontSize: 11.8,
                              fontWeight: FontWeight.w600,
                              color: cs.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_showPreview) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: isDark
                            ? cs.surfaceContainerHighest.withValues(alpha: 0.25)
                            : cs.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: cs.outlineVariant.withValues(alpha: 0.45),
                        ),
                      ),
                      child: DevOpsMarkdownView(
                        data: buildMesaAyudaClosureMarkdown(data),
                        fontSize: 11.8,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: cs.outlineVariant.withValues(
                    alpha: isDark ? 0.35 : 0.55,
                  ),
                ),
              ),
            ),
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.isTransitioningState)
                  TextButton(
                    onPressed: _handleCancel,
                    child: const Text('Cancelar'),
                  ),
                OutlinedButton(
                  onPressed: _handleSkip,
                  style: OutlinedButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: Text(
                    widget.isTransitioningState
                        ? 'Omitir y continuar'
                        : 'Omitir por ahora',
                  ),
                ),
                FilledButton.icon(
                  onPressed: data.hasAnyValue ? _handleSave : null,
                  icon: const Icon(Icons.save_rounded, size: 16),
                  label: Text(
                    widget.isTransitioningState
                        ? 'Guardar y continuar'
                        : 'Guardar en System Info',
                  ),
                  style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/procedimiento.dart';
import '../services/backup_service.dart';
import 'app_toast.dart';
import 'constellation_background.dart';

/// Abre el diálogo para generar un script de backup de una regla de negocio
/// (`SIR.PROCEDIMIENTODINAMICO`) permitiendo elegir el modo SQL
/// (`MERGE`, `INSERT` o `UPDATE`) y copiarlo al portapapeles o guardarlo como `.sql`.
Future<void> showDynamicBackupDialog(
  BuildContext context, {
  required Procedimiento procedimiento,
  required String ambiente,
  required String cdUsuario,
}) async {
  var selectedMode = DynamicScriptMode.merge;

  final choice = await showDialog<({bool copyOnly, DynamicScriptMode mode})>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        final cs = Theme.of(ctx).colorScheme;
        return AlertDialog(
          titlePadding: EdgeInsets.zero,
          title: const ConstellationDialogTitle(
            child: Text('Generar script de regla de negocio'),
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${procedimiento.cdProcedimiento} (${ambiente.toUpperCase()})',
                  style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Elegí el tipo de sentencia SQL sobre SIR.PROCEDIMIENTODINAMICO:',
                  style: Theme.of(
                    ctx,
                  ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<DynamicScriptMode>(
                    segments: const [
                      ButtonSegment(
                        value: DynamicScriptMode.merge,
                        label: Text('MERGE'),
                        icon: Icon(Icons.merge_type, size: 16),
                      ),
                      ButtonSegment(
                        value: DynamicScriptMode.insert,
                        label: Text('INSERT'),
                        icon: Icon(Icons.add_circle_outline, size: 16),
                      ),
                      ButtonSegment(
                        value: DynamicScriptMode.update,
                        label: Text('UPDATE'),
                        icon: Icon(Icons.edit_outlined, size: 16),
                      ),
                    ],
                    selected: {selectedMode},
                    onSelectionChanged: (selection) {
                      setDialogState(() => selectedMode = selection.first);
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancelar'),
            ),
            OutlinedButton.icon(
              onPressed: () =>
                  Navigator.of(ctx).pop((copyOnly: true, mode: selectedMode)),
              icon: const Icon(Icons.copy, size: 16),
              label: const Text('Copiar script'),
            ),
            FilledButton.icon(
              onPressed: () =>
                  Navigator.of(ctx).pop((copyOnly: false, mode: selectedMode)),
              icon: const Icon(Icons.save_alt, size: 16),
              label: const Text('Guardar .sql'),
            ),
          ],
        );
      },
    ),
  );

  if (choice == null || !context.mounted) return;

  try {
    if (choice.copyOnly) {
      final script = BackupService.buildDynamicScript(
        procedimiento,
        ambiente,
        cdUsuario,
        mode: choice.mode,
      );
      await Clipboard.setData(ClipboardData(text: script));
      if (context.mounted) {
        AppToast.success('Script ${choice.mode.label} copiado al portapapeles');
      }
      return;
    }

    final savedPath = await BackupService.exportar(
      procedimiento,
      ambiente,
      cdUsuario,
      mode: choice.mode,
    );
    if (savedPath != null && context.mounted) {
      AppToast.successWithAction(
        'Backup ${choice.mode.label} exportado correctamente',
        detail: savedPath,
        actionLabel: 'Abrir ubicación',
        onAction: () => unawaited(BackupService.revealInExplorer(savedPath)),
      );
    }
  } catch (e) {
    if (context.mounted) {
      AppToast.error('Error al exportar backup: $e');
    }
  }
}

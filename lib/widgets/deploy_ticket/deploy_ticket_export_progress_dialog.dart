import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../../models/azure_devops_models.dart';
import '../../models/deploy_ticket.dart';
import '../../services/backup_service.dart';
import '../../services/deploy_ticket_exporter_service.dart';
import '../app_toast.dart';
import '../floating_window.dart' show showFloatingDialog;
import 'azure_devops_upload_ticket_files_dialog.dart';
import 'deploy_ticket_artifact_selector.dart';

/// Diálogo modal interactivo para exportar selectivamente los artefactos de un
/// Pase a Producción.
///
/// Permite al usuario elegir qué scripts/artefactos del ticket exportar (con el
/// mismo selector que Push Hotfix), activar o desactivar la Planilla Excel
/// (`.xlsx`) y el Script de Auditoría (`PASEAMBIENTESCRIPT`), elegir el
/// directorio destino, supervisar el progreso en tiempo real y abrir la carpeta
/// generada en primer plano.
class DeployTicketExportProgressDialog extends StatefulWidget {
  final DeployTicket ticket;
  final void Function([List<ExportedDeployFile>? result])? onClose;

  /// Servicio opcional inyectable para pruebas unitarias/widget.
  final DeployTicketExporterService? exporterService;

  /// Callback opcional para seleccionar directorio (inyectable en pruebas).
  final Future<String?> Function(String? initialDirectory)? directoryPicker;

  /// Directorio inicial opcional (inyectable en pruebas).
  final String? initialTargetDirectory;

  const DeployTicketExportProgressDialog({
    super.key,
    required this.ticket,
    this.onClose,
    this.exporterService,
    this.directoryPicker,
    this.initialTargetDirectory,
  });

  /// Muestra el modal de exportación para un ticket específico.
  /// Se monta usando `showFloatingDialog` para asegurar que quede por encima de
  /// las ventanas flotantes en el sistema de ventanas de la aplicación.
  static Future<List<ExportedDeployFile>?> show(
    BuildContext context, {
    required DeployTicket ticket,
  }) {
    return showFloatingDialog<List<ExportedDeployFile>>(
      context,
      (ctx, close) =>
          DeployTicketExportProgressDialog(ticket: ticket, onClose: close),
    );
  }

  @override
  State<DeployTicketExportProgressDialog> createState() =>
      _DeployTicketExportProgressDialogState();
}

class _DeployTicketExportProgressDialogState
    extends State<DeployTicketExportProgressDialog> {
  late final List<DeployArtifactItem> _allArtifacts;
  final Set<String> _selectedArtifactKeys = {};
  String? _selectedCategoryFilter;

  bool _includeExcel = true;
  bool _includeAuditScript = true;

  bool _isExporting = false;
  String _currentStep = 'Configura los artefactos y el destino de exportación';
  double _progress = 0.0;
  String? _selectedRootDirectory;
  String? _targetDirectory;
  List<ExportedDeployFile>? _result;
  String? _errorMessage;

  bool get _hasAnythingSelected =>
      _selectedArtifactKeys.isNotEmpty || _includeExcel || _includeAuditScript;

  @override
  void initState() {
    super.initState();
    _allArtifacts = collectDeployTicketArtifacts(widget.ticket);
    _selectedArtifactKeys.addAll(
      _allArtifacts
          .where((a) => !a.initiallyExcluded)
          .map((a) => a.selectionKey),
    );
    if (widget.initialTargetDirectory != null &&
        widget.initialTargetDirectory!.trim().isNotEmpty) {
      _selectedRootDirectory = widget.initialTargetDirectory!.trim();
    } else {
      _loadSavedExportDir();
    }
  }

  Future<void> _loadSavedExportDir() async {
    try {
      final savedDir = await DeployTicketExporterService.getExportRootDir(
        ticket: widget.ticket,
      );
      if (!mounted) return;
      if (savedDir != null &&
          savedDir.trim().isNotEmpty &&
          Directory(savedDir).existsSync()) {
        setState(() {
          _selectedRootDirectory = savedDir.trim();
        });
      }
    } catch (_) {}
  }

  void _closeDialog([List<ExportedDeployFile>? result]) {
    if (widget.onClose != null) {
      widget.onClose!(result);
    } else {
      Navigator.of(context).maybePop(result);
    }
  }

  void _toggleArtifactSelection(DeployArtifactItem item, bool? selected) {
    if (_isExporting) return;
    setState(() {
      if (selected ?? !_selectedArtifactKeys.contains(item.selectionKey)) {
        _selectedArtifactKeys.add(item.selectionKey);
      } else {
        _selectedArtifactKeys.remove(item.selectionKey);
      }
    });
  }

  void _selectAllArtifacts() {
    if (_isExporting) return;
    setState(() {
      _selectedArtifactKeys
        ..clear()
        ..addAll(_allArtifacts.map((a) => a.selectionKey));
    });
  }

  void _deselectAllArtifacts() {
    if (_isExporting) return;
    setState(() {
      _selectedArtifactKeys.clear();
    });
  }

  Future<String?> _pickDirectory() async {
    final current = _selectedRootDirectory;
    final initialDir = (current != null && Directory(current).existsSync())
        ? current
        : null;
    final picker = widget.directoryPicker;
    final selectedPath = picker != null
        ? await picker(initialDir)
        : await FilePicker.getDirectoryPath(
            dialogTitle:
                'Selecciona la carpeta donde guardar los artefactos del pase',
            initialDirectory: initialDir,
          );

    if (selectedPath == null || selectedPath.trim().isEmpty) {
      return null;
    }

    final trimmed = selectedPath.trim();
    if (widget.directoryPicker == null) {
      await DeployTicketExporterService.saveExportRootDir(
        trimmed,
        ticketId: widget.ticket.id,
      );
    }

    if (mounted) {
      setState(() {
        _selectedRootDirectory = trimmed;
      });
    }
    return trimmed;
  }

  Future<void> _startExport() async {
    if (!_hasAnythingSelected) {
      AppToast.warning(
        'Selecciona al menos un archivo o complemento a exportar',
      );
      return;
    }

    try {
      var selectedPath = _selectedRootDirectory?.trim();
      if (selectedPath == null || selectedPath.isEmpty) {
        selectedPath = await _pickDirectory();
        if (selectedPath == null || selectedPath.isEmpty) {
          return;
        }
      }

      final filteredTicket = buildFilteredDeployTicket(
        ticket: widget.ticket,
        allArtifacts: _allArtifacts,
        selectedArtifactKeys: _selectedArtifactKeys,
      );

      setState(() {
        _targetDirectory = selectedPath;
        _isExporting = true;
        _errorMessage = null;
        _result = null;
        _progress = 0.05;
        _currentStep = 'Iniciando exportación en $selectedPath...';
      });

      final service =
          widget.exporterService ?? DeployTicketExporterService.instance;
      final result = await service.exportarTicket(
        ticket: filteredTicket,
        targetDirectoryPath: selectedPath,
        includeExcel: _includeExcel,
        includeAuditScript: _includeAuditScript,
        onProgress: (progress) {
          if (mounted) {
            setState(() {
              _currentStep = progress.mensaje;
              _progress = progress.porcentaje;
            });
          }
        },
      );

      if (mounted) {
        // La carpeta final PaseScriptAmbiente{yyyymmdd} donde se guardaron los archivos
        final finalFolder = result.isNotEmpty
            ? File(result.first.rutaCompleta).parent.path
            : selectedPath;

        setState(() {
          _targetDirectory = finalFolder;
          _isExporting = false;
          _result = result;
          _progress = 1.0;
          _currentStep = '¡Exportación completada con éxito!';
        });

        AppToast.success(
          'Pase exportado con éxito (${result.length} archivos generados)',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isExporting = false;
          _errorMessage = e.toString();
          _currentStep = 'Ocurrió un error al exportar';
        });
        AppToast.error('Error al exportar pase: $e');
      }
    }
  }

  void _backToConfiguration() {
    if (_isExporting) return;
    setState(() {
      _result = null;
      _errorMessage = null;
      _progress = 0.0;
      _currentStep = 'Configura los artefactos y el destino de exportación';
    });
  }

  Future<void> _openTargetFolder() async {
    final folder = _targetDirectory;
    if (folder == null || folder.trim().isEmpty) return;
    final opened = await BackupService.openFolderInExplorer(folder);
    if (!opened && mounted) {
      AppToast.error('No se pudo abrir la carpeta: $folder');
    }
  }

  void _openUploadExportedToAzure(int workItemId) {
    final generated = _result;
    showAzureDevOpsUploadTicketFilesDialog(
      context,
      ticket: widget.ticket,
      workItemId: workItemId,
      preGeneratedFiles: (generated != null && generated.isNotEmpty)
          ? generated
          : null,
      refreshTicketBeforeGenerate:
          (generated == null || generated.isEmpty) &&
          widget.ticket.id.trim().isNotEmpty,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      elevation: 12,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 700),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.drive_folder_upload_rounded,
                      color: cs.primary,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Exportar Pase de Producción',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            fontSize: 17,
                          ),
                        ),
                        Text(
                          'Ticket: ${widget.ticket.numeroSolicitud.isEmpty ? "Sin N°" : widget.ticket.numeroSolicitud} '
                          '| BD: ${widget.ticket.database ?? "Desa"} '
                          '| Versión: ${widget.ticket.version}',
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark
                                ? Colors.grey.shade400
                                : Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!_isExporting)
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
                      onPressed: () => _closeDialog(_result),
                      tooltip: 'Cerrar',
                    ),
                ],
              ),
              const SizedBox(height: 18),
              const Divider(height: 1),
              const SizedBox(height: 18),

              // Progress status & indicator
              if (_isExporting) ...[
                Row(
                  children: [
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _currentStep,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      '${(_progress * 100).toInt()}%',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: cs.primary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: _progress,
                  minHeight: 8,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 12),
                Text(
                  'Generando scripts con nomenclatura oficial, extrayendo reglas de negocio, '
                  'paquetes, funciones, RSQL y construyendo el Excel oficial y script de auditoría...',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: isDark ? Colors.grey.shade400 : Colors.grey.shade600,
                  ),
                ),
              ] else if (_result != null) ...[
                // Success state
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.green.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.green.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.check_circle_rounded,
                        color: Colors.green,
                        size: 28,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Archivos generados correctamente',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: Colors.green,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Carpeta: ${_targetDirectory ?? ""}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: isDark
                                    ? Colors.grey.shade300
                                    : Colors.grey.shade700,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                // Summary counts (dinámicos según lo que se eligió exportar)
                Builder(
                  builder: (_) {
                    final excelCount = _result!
                        .where((f) => f.categoria == 'EXCEL')
                        .length;
                    final auditCount = _result!
                        .where((f) => f.categoria == 'SCRIPT_AUDITORIA')
                        .length;
                    final scriptsCount =
                        _result!.length - excelCount - auditCount;
                    return Row(
                      children: [
                        _buildSummaryBadge(
                          'Scripts',
                          '$scriptsCount',
                          Icons.code_rounded,
                          Colors.blue,
                          isDark,
                        ),
                        const SizedBox(width: 10),
                        _buildSummaryBadge(
                          'Planilla XLSX',
                          '$excelCount',
                          Icons.table_chart_rounded,
                          Colors.green.shade700,
                          isDark,
                        ),
                        const SizedBox(width: 10),
                        _buildSummaryBadge(
                          'Auditoría SQL',
                          '$auditCount',
                          Icons.playlist_add_check_circle_rounded,
                          Colors.amber.shade800,
                          isDark,
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 14),
                // File list preview
                const Text(
                  'Archivos creados:',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: isDark
                          ? const Color(0xFF161619)
                          : Colors.grey.shade100,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: isDark
                            ? Colors.grey.shade800
                            : Colors.grey.shade300,
                      ),
                    ),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _result!.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (ctx, index) {
                        final file = _result![index];
                        final filename = file.nombreArchivo;
                        final isExcel = filename.endsWith('.xlsx');
                        final isScriptAuditoria = filename.startsWith(
                          'pase_script_',
                        );
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 4,
                            horizontal: 4,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                isExcel
                                    ? Icons.table_chart_rounded
                                    : isScriptAuditoria
                                    ? Icons.verified_rounded
                                    : Icons.description_outlined,
                                size: 16,
                                color: isExcel
                                    ? Colors.green
                                    : isScriptAuditoria
                                    ? Colors.amber.shade700
                                    : cs.primary,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  filename,
                                  style: const TextStyle(
                                    fontFamily: 'Consolas',
                                    fontSize: 11.5,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ] else if (_errorMessage != null) ...[
                // Error state
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: Colors.red.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        color: Colors.red,
                        size: 28,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Error durante la exportación',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                                color: Colors.red,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _errorMessage!,
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? Colors.red.shade200
                                    : Colors.red.shade900,
                              ),
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
              ] else ...[
                // Configuration / selective export state
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Selector de carpeta destino
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.03)
                                : Colors.grey.shade50,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isDark
                                  ? Colors.white12
                                  : Colors.grey.shade300,
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.folder_outlined,
                                size: 18,
                                color: cs.primary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Carpeta destino',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                        color: isDark
                                            ? Colors.white70
                                            : Colors.black87,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      _selectedRootDirectory ??
                                          'Se solicitará al pulsar Exportar',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontFamily:
                                            _selectedRootDirectory != null
                                            ? 'Consolas'
                                            : null,
                                        fontStyle:
                                            _selectedRootDirectory == null
                                            ? FontStyle.italic
                                            : null,
                                        color: isDark
                                            ? Colors.grey.shade400
                                            : Colors.grey.shade700,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton.icon(
                                key: const ValueKey('export_pick_folder_btn'),
                                onPressed: _pickDirectory,
                                icon: const Icon(
                                  Icons.folder_open_rounded,
                                  size: 15,
                                ),
                                label: Text(
                                  _selectedRootDirectory == null
                                      ? 'Elegir...'
                                      : 'Cambiar',
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),

                        // Checklist de artefactos/scripts (igual que PushHotfixDialog)
                        DeployTicketArtifactSelectorPanel(
                          allArtifacts: _allArtifacts,
                          selectedArtifactKeys: _selectedArtifactKeys,
                          selectedCategoryFilter: _selectedCategoryFilter,
                          enabled: !_isExporting,
                          title: 'Archivos / Scripts a exportar',
                          checkboxKeyPrefix: 'export_artifact_checkbox',
                          maxListHeight: 220,
                          onCategoryFilterChanged: (cat) {
                            setState(() {
                              _selectedCategoryFilter = cat;
                            });
                          },
                          onToggleItem: _toggleArtifactSelection,
                          onSelectAll: _selectAllArtifacts,
                          onDeselectAll: _deselectAllArtifacts,
                        ),
                        const SizedBox(height: 12),

                        // Archivos complementarios del pase
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.03)
                                : Colors.grey.shade50,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: isDark
                                  ? Colors.white12
                                  : Colors.grey.shade300,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.library_add_check_outlined,
                                    size: 16,
                                    color: cs.primary,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Archivos complementarios del pase:',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                      color: isDark
                                          ? Colors.white
                                          : Colors.black87,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 16,
                                runSpacing: 4,
                                children: [
                                  InkWell(
                                    onTap: () => setState(
                                      () => _includeExcel = !_includeExcel,
                                    ),
                                    borderRadius: BorderRadius.circular(6),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 2,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          SizedBox(
                                            width: 26,
                                            height: 26,
                                            child: Checkbox(
                                              key: const ValueKey(
                                                'export_include_excel_checkbox',
                                              ),
                                              value: _includeExcel,
                                              visualDensity:
                                                  VisualDensity.compact,
                                              materialTapTargetSize:
                                                  MaterialTapTargetSize
                                                      .shrinkWrap,
                                              onChanged: (v) => setState(
                                                () =>
                                                    _includeExcel = v ?? false,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Icon(
                                            Icons.table_chart_rounded,
                                            size: 15,
                                            color: Colors.green.shade600,
                                          ),
                                          const SizedBox(width: 5),
                                          const Text(
                                            'Planilla Excel (.xlsx)',
                                            style: TextStyle(fontSize: 12),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  InkWell(
                                    onTap: () => setState(
                                      () => _includeAuditScript =
                                          !_includeAuditScript,
                                    ),
                                    borderRadius: BorderRadius.circular(6),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 2,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          SizedBox(
                                            width: 26,
                                            height: 26,
                                            child: Checkbox(
                                              key: const ValueKey(
                                                'export_include_audit_checkbox',
                                              ),
                                              value: _includeAuditScript,
                                              visualDensity:
                                                  VisualDensity.compact,
                                              materialTapTargetSize:
                                                  MaterialTapTargetSize
                                                      .shrinkWrap,
                                              onChanged: (v) => setState(
                                                () => _includeAuditScript =
                                                    v ?? false,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Icon(
                                            Icons.verified_rounded,
                                            size: 15,
                                            color: Colors.amber.shade700,
                                          ),
                                          const SizedBox(width: 5),
                                          const Text(
                                            'Script de Auditoría (PASEAMBIENTESCRIPT)',
                                            style: TextStyle(fontSize: 12),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],

              const SizedBox(height: 18),
              // Footer Buttons
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (_result != null) ...[
                    TextButton.icon(
                      icon: const Icon(Icons.tune_rounded, size: 16),
                      label: const Text('Configurar'),
                      onPressed: _backToConfiguration,
                    ),
                    const Spacer(),
                    if (_result!.isNotEmpty &&
                        extractAzureDevOpsWorkItemId(url: widget.ticket.url) !=
                            null) ...[
                      FilledButton.tonalIcon(
                        icon: const Icon(
                          Icons.cloud_upload_outlined,
                          size: 16,
                          color: Color(0xFF0078D4),
                        ),
                        label: const Text('Subir a Azure'),
                        onPressed: () => _openUploadExportedToAzure(
                          extractAzureDevOpsWorkItemId(url: widget.ticket.url)!,
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    OutlinedButton.icon(
                      icon: const Icon(Icons.folder_open_rounded, size: 16),
                      label: const Text('Abrir Carpeta'),
                      onPressed: _openTargetFolder,
                    ),
                    const SizedBox(width: 10),
                    FilledButton.icon(
                      icon: const Icon(Icons.check_rounded, size: 16),
                      label: const Text('Listo'),
                      onPressed: () => _closeDialog(_result),
                    ),
                  ] else if (_errorMessage != null) ...[
                    OutlinedButton(
                      onPressed: _backToConfiguration,
                      child: const Text('Volver a configurar'),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton(
                      onPressed: () => _closeDialog(null),
                      child: const Text('Cerrar'),
                    ),
                    const SizedBox(width: 10),
                    FilledButton.icon(
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('Reintentar'),
                      onPressed: _startExport,
                    ),
                  ] else if (!_isExporting) ...[
                    TextButton(
                      onPressed: () => _closeDialog(null),
                      child: const Text('Cancelar'),
                    ),
                    const SizedBox(width: 10),
                    FilledButton.icon(
                      key: const ValueKey('export_start_btn'),
                      icon: const Icon(
                        Icons.drive_folder_upload_rounded,
                        size: 16,
                      ),
                      label: const Text('Exportar'),
                      onPressed: _hasAnythingSelected ? _startExport : null,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSummaryBadge(
    String label,
    String count,
    IconData icon,
    Color color,
    bool isDark,
  ) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: isDark
                          ? Colors.grey.shade400
                          : Colors.grey.shade600,
                    ),
                  ),
                  Text(
                    count,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

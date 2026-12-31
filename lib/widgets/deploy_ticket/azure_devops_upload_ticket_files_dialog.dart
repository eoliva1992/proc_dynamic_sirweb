import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../models/azure_devops_models.dart';
import '../../models/deploy_ticket.dart';
import '../../services/azure_devops_service.dart';
import '../../services/deploy_ticket_exporter_service.dart';
import '../../services/deploy_ticket_service.dart';
import '../../utils/ambiente_diff_resolver.dart';
import '../app_toast.dart';
import '../floating_window.dart' show showFloatingWindowResult;
import 'azure_devops_attachment_preview_dialog.dart';
import 'azure_devops_auth_dialog.dart';
import 'azure_devops_quick_action_dialogs.dart'
    show QuickActionFloatingWindowShell;
import 'deploy_ticket_artifact_selector.dart';
import 'devops_markdown_editor.dart';

/// Abre una ventana flotante completa para generar los archivos del ticket de
/// pase en un directorio temporal (o reutilizar los recién exportados),
/// seleccionar cuáles subir (todos seleccionados por defecto), cargarlos al
/// Work Item de Azure DevOps y eliminar los archivos temporales al finalizar.
///
/// Cuando [preGeneratedFiles] es `null`, los archivos se generan en una carpeta
/// temporal (`sirweb_pase_azdo_*`) mediante
/// [DeployTicketExporterService.exportarTicketATemporal] y se eliminan
/// automáticamente tras completar la subida o al cerrar/cancelar la ventana.
///
/// Cuando [preGeneratedFiles] se proporciona (por ejemplo, al abrir desde el
/// diálogo **Exportar Pase**), los archivos ya están guardados en el directorio
/// elegido por el usuario, por lo que **no** se eliminan al terminar.
Future<bool?> showAzureDevOpsUploadTicketFilesDialog(
  BuildContext context, {
  required DeployTicket ticket,
  required int workItemId,
  String? workItemTitle,
  String? workItemType,
  List<ExportedDeployFile>? preGeneratedFiles,
  bool selectBeforeGenerate = false,
  bool refreshTicketBeforeGenerate = false,
  Future<DeployTicket> Function()? ticketLoader,
  Future<TempDeployExportResult> Function({
    required DeployTicket ticket,
    void Function(DeployExportProgress progress)? onProgress,
  })?
  tempExporter,
  Future<TempDeployExportResult> Function({
    required DeployTicket ticket,
    bool includeExcel,
    bool includeAuditScript,
    void Function(DeployExportProgress progress)? onProgress,
  })?
  selectiveTempExporter,
  Future<LocalFileDiffData> Function(ExportedDeployFile file)? diffLoader,
  VoidCallback? onMutated,
}) {
  return showFloatingWindowResult<bool>(
    context,
    (ctx, close) => _AzureDevOpsUploadTicketFilesDialog(
      ticket: ticket,
      workItemId: workItemId,
      workItemTitle: workItemTitle,
      workItemType: workItemType,
      preGeneratedFiles: preGeneratedFiles,
      selectBeforeGenerate: selectBeforeGenerate,
      refreshTicketBeforeGenerate: refreshTicketBeforeGenerate,
      ticketLoader: ticketLoader,
      tempExporter: tempExporter,
      selectiveTempExporter: selectiveTempExporter,
      diffLoader: diffLoader,
      onMutated: onMutated,
      onClose: close,
    ),
  );
}

enum _FileUploadStatus { pending, uploading, uploaded, failed }

class _AzureDevOpsUploadTicketFilesDialog extends StatefulWidget {
  final DeployTicket ticket;
  final int workItemId;
  final String? workItemTitle;
  final String? workItemType;
  final List<ExportedDeployFile>? preGeneratedFiles;
  final bool selectBeforeGenerate;
  final bool refreshTicketBeforeGenerate;
  final Future<DeployTicket> Function()? ticketLoader;
  final Future<TempDeployExportResult> Function({
    required DeployTicket ticket,
    void Function(DeployExportProgress progress)? onProgress,
  })?
  tempExporter;
  final Future<TempDeployExportResult> Function({
    required DeployTicket ticket,
    bool includeExcel,
    bool includeAuditScript,
    void Function(DeployExportProgress progress)? onProgress,
  })?
  selectiveTempExporter;
  final Future<LocalFileDiffData> Function(ExportedDeployFile file)? diffLoader;
  final VoidCallback? onMutated;
  final void Function([bool? result]) onClose;

  const _AzureDevOpsUploadTicketFilesDialog({
    required this.ticket,
    required this.workItemId,
    this.workItemTitle,
    this.workItemType,
    this.preGeneratedFiles,
    this.selectBeforeGenerate = false,
    this.refreshTicketBeforeGenerate = false,
    this.ticketLoader,
    this.tempExporter,
    this.selectiveTempExporter,
    this.diffLoader,
    this.onMutated,
    required this.onClose,
  });

  @override
  State<_AzureDevOpsUploadTicketFilesDialog> createState() =>
      _AzureDevOpsUploadTicketFilesDialogState();
}

class _AzureDevOpsUploadTicketFilesDialogState
    extends State<_AzureDevOpsUploadTicketFilesDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final TextEditingController _commentCtrl = TextEditingController();

  // Estado de selección previa de artefactos (cuando selectBeforeGenerate = true)
  bool _configuringSelection = false;
  late DeployTicket _selectionTicket;
  List<DeployArtifactItem> _allArtifacts = const [];
  final Set<String> _selectedArtifactKeys = <String>{};
  String? _selectedCategoryFilter;
  bool _includeExcel = true;
  bool _includeAuditScript = true;

  // Estado de generación de archivos del pase
  bool _generating = false;
  double _generateProgress = 0.0;
  String _generateStep = 'Preparando generación de archivos del pase...';
  String? _generateError;
  TempDeployExportResult? _tempResult;
  List<ExportedDeployFile> _files = const [];
  final Set<String> _selectedPaths = <String>{};
  final Map<String, _FileUploadStatus> _fileStatuses =
      <String, _FileUploadStatus>{};
  final Map<String, String> _fileErrors = <String, String>{};

  // Estado de subida a Azure
  bool _uploading = false;
  int _uploadIndex = 0;
  int _uploadTotal = 0;
  String _currentUploadFileName = '';
  bool _notificarInvolucrados = true;
  bool _anyMutated = false;

  // Estado de adjuntos existentes en Azure DevOps
  bool _loadingDetail = true;
  String? _detailError;
  AzureDevOpsWorkItemDetail? _detail;
  String? _busyAttachmentId;

  bool get _isTempMode => widget.preGeneratedFiles == null;

  bool get _hasAnythingSelectedForGeneration =>
      _selectedArtifactKeys.isNotEmpty || _includeExcel || _includeAuditScript;

  void _initSelectionFromTicket(DeployTicket ticket) {
    _selectionTicket = ticket;
    _allArtifacts = collectDeployTicketArtifacts(ticket);
    _selectedArtifactKeys
      ..clear()
      ..addAll(
        _allArtifacts
            .where((a) => !a.initiallyExcluded)
            .map((a) => a.selectionKey),
      );
    _selectedCategoryFilter = null;
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _initSelectionFromTicket(widget.ticket);
    _loadWorkItemDetail();
    if (widget.preGeneratedFiles != null) {
      _setFilesList(widget.preGeneratedFiles!);
    } else if (widget.selectBeforeGenerate) {
      _configuringSelection = true;
      _refreshSelectionTicketIfNeeded();
    } else {
      _generateTempFiles();
    }
  }

  Future<void> _refreshSelectionTicketIfNeeded() async {
    final needsRefresh =
        widget.ticketLoader != null ||
        (widget.refreshTicketBeforeGenerate &&
            widget.ticket.id.trim().isNotEmpty);
    if (!needsRefresh) return;
    try {
      final fresh = await _resolveFreshTicket();
      if (!mounted || !_configuringSelection) return;
      setState(() {
        _initSelectionFromTicket(fresh);
      });
    } catch (_) {
      // Conservar la versión inicial si no se pudo refrescar
    }
  }

  void _toggleArtifactSelection(DeployArtifactItem item, bool? selected) {
    if (_generating || _uploading) return;
    setState(() {
      if (selected ?? !_selectedArtifactKeys.contains(item.selectionKey)) {
        _selectedArtifactKeys.add(item.selectionKey);
      } else {
        _selectedArtifactKeys.remove(item.selectionKey);
      }
    });
  }

  void _selectAllArtifacts() {
    if (_generating || _uploading) return;
    setState(() {
      _selectedArtifactKeys
        ..clear()
        ..addAll(_allArtifacts.map((a) => a.selectionKey));
    });
  }

  void _deselectAllArtifacts() {
    if (_generating || _uploading) return;
    setState(() {
      _selectedArtifactKeys.clear();
    });
  }

  Future<void> _returnToArtifactSelection() async {
    if (_generating || _uploading) return;
    await _cleanupTempIfAny();
    if (!mounted) return;
    setState(() {
      _configuringSelection = true;
      _generateError = null;
      _files = const [];
      _selectedPaths.clear();
      _fileStatuses.clear();
      _fileErrors.clear();
    });
  }

  @override
  void dispose() {
    final pendingTemp = _tempResult;
    _tempResult = null;
    if (pendingTemp != null) {
      unawaited(pendingTemp.cleanup());
    }
    _tabController.dispose();
    _commentCtrl.dispose();
    super.dispose();
  }

  void _setFilesList(List<ExportedDeployFile> files) {
    _files = List<ExportedDeployFile>.unmodifiable(files);
    _selectedPaths
      ..clear()
      ..addAll(files.map((f) => f.rutaCompleta));
    _fileStatuses
      ..clear()
      ..addEntries(
        files.map((f) => MapEntry(f.rutaCompleta, _FileUploadStatus.pending)),
      );
    _fileErrors.clear();
  }

  Future<void> _cleanupTempIfAny() async {
    final temp = _tempResult;
    _tempResult = null;
    if (temp != null) {
      await temp.cleanup();
    }
  }

  Future<void> _openLocalFilePreview(
    ExportedDeployFile file,
    String categoryLabel,
  ) async {
    Future<LocalFileDiffData> Function()? effectiveDiffLoader;
    String? diffLabel;
    if (file.supportsTargetDiff) {
      diffLabel = AmbienteDiffResolver.formatDiffTargetShortLabel(
        file.targetAmbiente,
      );
      effectiveDiffLoader = () async {
        if (widget.diffLoader != null) {
          return widget.diffLoader!(file);
        }
        final baseline = await DeployTicketExporterService.instance
            .obtenerBaselineDestinoParaDiff(file);
        return LocalFileDiffData(
          origText: baseline.origText,
          modText: baseline.modText,
          origLabel: baseline.origLabel,
          modLabel: baseline.modLabel,
          isNewInTarget: baseline.isNewInTarget,
          infoNote: baseline.infoNote,
        );
      };
    }

    await showLocalFilePreviewDialog(
      context,
      filePath: file.rutaCompleta,
      fileName: file.nombreArchivo,
      byteSize: file.byteSize,
      subtitle: categoryLabel,
      diffLoader: effectiveDiffLoader,
      diffLabel: diffLabel,
    );
  }

  Future<void> _closeDialog() async {
    if (_uploading) return;
    await _cleanupTempIfAny();
    if (!mounted) return;
    widget.onClose(_anyMutated ? true : null);
  }

  Future<DeployTicket> _resolveFreshTicket() async {
    if (widget.ticketLoader != null) {
      return widget.ticketLoader!();
    }
    final ticketId = widget.ticket.id.trim();
    if (widget.refreshTicketBeforeGenerate && ticketId.isNotEmpty) {
      return DeployTicketService.instance.getById(ticketId);
    }
    return widget.ticket;
  }

  Future<void> _generateTempFiles() async {
    if (widget.selectBeforeGenerate && !_hasAnythingSelectedForGeneration) {
      AppToast.warning(
        'Selecciona al menos un archivo o complemento para generar.',
      );
      return;
    }

    await _cleanupTempIfAny();
    if (!mounted) return;
    final needsTicketRefresh =
        !widget.selectBeforeGenerate &&
        (widget.ticketLoader != null ||
            (widget.refreshTicketBeforeGenerate &&
                widget.ticket.id.trim().isNotEmpty));
    setState(() {
      _configuringSelection = false;
      _generating = true;
      _generateProgress = 0.05;
      _generateStep = needsTicketRefresh
          ? 'Obteniendo versión más reciente del ticket...'
          : 'Generando artefactos del pase en carpeta temporal...';
      _generateError = null;
      _files = const [];
      _selectedPaths.clear();
      _fileStatuses.clear();
      _fileErrors.clear();
    });

    try {
      final DeployTicket ticketToExport;
      if (widget.selectBeforeGenerate) {
        ticketToExport = buildFilteredDeployTicket(
          ticket: _selectionTicket,
          allArtifacts: _allArtifacts,
          selectedArtifactKeys: _selectedArtifactKeys,
        );
      } else {
        ticketToExport = await _resolveFreshTicket();
        if (!mounted) return;
        if (needsTicketRefresh) {
          setState(() {
            _generateStep =
                'Generando artefactos del pase en carpeta temporal...';
            _generateProgress = 0.10;
          });
        }
      }

      void onProgress(DeployExportProgress progress) {
        if (!mounted) return;
        setState(() {
          _generateStep = progress.mensaje;
          _generateProgress = progress.porcentaje;
        });
      }

      final TempDeployExportResult tempResult;
      if (widget.selectiveTempExporter != null) {
        tempResult = await widget.selectiveTempExporter!(
          ticket: ticketToExport,
          includeExcel: _includeExcel,
          includeAuditScript: _includeAuditScript,
          onProgress: onProgress,
        );
      } else if (widget.tempExporter != null) {
        tempResult = await widget.tempExporter!(
          ticket: ticketToExport,
          onProgress: onProgress,
        );
      } else {
        tempResult = await DeployTicketExporterService.instance
            .exportarTicketATemporal(
              ticket: ticketToExport,
              includeExcel: _includeExcel,
              includeAuditScript: _includeAuditScript,
              onProgress: onProgress,
            );
      }

      if (!mounted) {
        await tempResult.cleanup();
        return;
      }

      setState(() {
        _tempResult = tempResult;
        _setFilesList(tempResult.files);
        _generating = false;
        _generateProgress = 1.0;
        _generateStep = 'Archivos listos (${tempResult.files.length})';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _generating = false;
        _generateError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _loadWorkItemDetail({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loadingDetail = true;
        _detailError = null;
      });
    }
    try {
      final detail = await AzureDevOpsService.instance.getWorkItemDetail(
        widget.workItemId,
        incluirComentarios: false,
      );
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loadingDetail = false;
        _detailError = null;
      });
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed && mounted) {
          await _loadWorkItemDetail(silent: silent);
          return;
        }
      }
      if (!mounted) return;
      setState(() {
        _detailError = e.message;
        _loadingDetail = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _detailError = e.toString().replaceFirst('Exception: ', '');
        _loadingDetail = false;
      });
    }
  }

  List<ExportedDeployFile> get _selectedFiles =>
      _files.where((f) => _selectedPaths.contains(f.rutaCompleta)).toList();

  int get _selectedTotalBytes =>
      _selectedFiles.fold<int>(0, (acc, f) => acc + f.byteSize);

  void _selectAll() {
    setState(() {
      _selectedPaths
        ..clear()
        ..addAll(
          _files
              .where(
                (f) =>
                    _fileStatuses[f.rutaCompleta] != _FileUploadStatus.uploaded,
              )
              .map((f) => f.rutaCompleta),
        );
    });
  }

  void _selectNone() {
    setState(() {
      _selectedPaths.clear();
    });
  }

  Future<void> _uploadSelectedFiles() async {
    final toUpload = _selectedFiles;
    if (toUpload.isEmpty || _uploading || _generating) return;

    setState(() {
      _uploading = true;
      _uploadIndex = 0;
      _uploadTotal = toUpload.length;
      _currentUploadFileName = '';
      for (final f in toUpload) {
        _fileErrors.remove(f.rutaCompleta);
      }
    });

    var currentRev = _detail?.summary.rev;
    final comment = _commentCtrl.text.trim();
    var uploadedCount = 0;
    var failedCount = 0;
    var abortedByAuth = false;

    for (var i = 0; i < toUpload.length; i++) {
      final item = toUpload[i];
      if (!mounted) break;
      setState(() {
        _uploadIndex = i + 1;
        _currentUploadFileName = item.nombreArchivo;
        _fileStatuses[item.rutaCompleta] = _FileUploadStatus.uploading;
      });

      try {
        final file = File(item.rutaCompleta);
        if (!await file.exists()) {
          throw Exception(
            'Archivo no encontrado en disco: ${item.nombreArchivo}',
          );
        }
        final bytes = await file.readAsBytes();

        Future<void> performUpload() async {
          await AzureDevOpsService.instance.uploadAttachment(
            widget.workItemId,
            fileName: item.nombreArchivo,
            bytes: bytes,
            comentario: comment.isEmpty ? null : comment,
            expectedRev: currentRev,
            notificarInvolucrados: _notificarInvolucrados,
            project: _detail?.summary.project,
          );
        }

        try {
          await performUpload();
        } on AzureDevOpsApiException catch (e) {
          if (e.isRevisionConflict) {
            // Refrescar revisión del Work Item y reintentar una vez
            final refreshed = await AzureDevOpsService.instance
                .getWorkItemDetail(
                  widget.workItemId,
                  incluirComentarios: false,
                );
            currentRev = refreshed.summary.rev;
            if (mounted) {
              setState(() => _detail = refreshed);
            }
            await performUpload();
          } else {
            rethrow;
          }
        }

        if (currentRev != null) {
          currentRev = currentRev + 1;
        }
        uploadedCount++;
        _anyMutated = true;
        if (mounted) {
          setState(() {
            _fileStatuses[item.rutaCompleta] = _FileUploadStatus.uploaded;
            _selectedPaths.remove(item.rutaCompleta);
            _fileErrors.remove(item.rutaCompleta);
          });
        }
      } on AzureDevOpsApiException catch (e) {
        failedCount++;
        if (mounted) {
          setState(() {
            _fileStatuses[item.rutaCompleta] = _FileUploadStatus.failed;
            _fileErrors[item.rutaCompleta] = e.message;
          });
        }
        if (e.isAuthError) {
          abortedByAuth = true;
          AppToast.error(e.message);
          if (mounted) {
            await AzureDevOpsAuthDialog.show(context, renewalReason: e.message);
          }
          break;
        }
      } catch (e) {
        failedCount++;
        final msg = e.toString().replaceFirst('Exception: ', '');
        if (mounted) {
          setState(() {
            _fileStatuses[item.rutaCompleta] = _FileUploadStatus.failed;
            _fileErrors[item.rutaCompleta] = msg;
          });
        }
      }
    }

    if (!mounted) {
      await _cleanupTempIfAny();
      return;
    }

    // Si todos los seleccionados se subieron sin errores y estamos en modo
    // temporal, eliminar de inmediato la carpeta temporal.
    var tempCleanedAfterUpload = false;
    if (failedCount == 0 && uploadedCount > 0 && _isTempMode) {
      await _cleanupTempIfAny();
      tempCleanedAfterUpload = true;
    }

    setState(() {
      _uploading = false;
      _currentUploadFileName = '';
    });

    if (uploadedCount > 0) {
      widget.onMutated?.call();
      await _loadWorkItemDetail(silent: true);
    }

    if (!mounted) return;

    if (failedCount == 0 && uploadedCount > 0) {
      final suffix = tempCleanedAfterUpload ? ' (temporales eliminados)' : '';
      AppToast.success(
        uploadedCount == 1
            ? '1 archivo subido a Azure DevOps$suffix'
            : '$uploadedCount archivos subidos a Azure DevOps$suffix',
      );
      _tabController.animateTo(1);
    } else if (uploadedCount > 0 && failedCount > 0) {
      AppToast.warning(
        'Se subieron $uploadedCount archivo(s), pero $failedCount fallaron. '
        'Puedes reintentar los marcados.',
      );
    } else if (!abortedByAuth && failedCount > 0) {
      AppToast.error(
        'No se pudieron subir los archivos seleccionados. Revisa el detalle.',
      );
    }
  }

  Future<void> _downloadAttachment(AzureDevOpsAttachmentSummary att) async {
    if (att.id.isEmpty || _busyAttachmentId != null) return;
    setState(() => _busyAttachmentId = att.id);
    try {
      final bytes = await AzureDevOpsService.instance.downloadAttachment(
        att.id,
        fileName: att.fileName,
        project: _detail?.summary.project,
      );
      if (!mounted) return;
      final targetPath = await FilePicker.saveFile(
        dialogTitle: 'Guardar adjunto de Azure DevOps',
        fileName: att.fileName.isNotEmpty ? att.fileName : 'adjunto.bin',
      );
      if (targetPath == null || targetPath.trim().isEmpty) return;
      await File(targetPath).writeAsBytes(bytes, flush: true);
      AppToast.success('Adjunto guardado en $targetPath');
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      AppToast.error(e.message);
      if (e.isAuthError) {
        await AzureDevOpsAuthDialog.show(context, renewalReason: e.message);
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(
        'Error al descargar adjunto: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    } finally {
      if (mounted) {
        setState(() => _busyAttachmentId = null);
      }
    }
  }

  Future<void> _deleteAttachment(AzureDevOpsAttachmentSummary att) async {
    final detail = _detail;
    if (detail == null || att.id.isEmpty || _busyAttachmentId != null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar adjunto'),
        content: Text(
          '¿Deseas eliminar "${att.fileName}" del Work Item #${widget.workItemId}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busyAttachmentId = att.id);
    try {
      await AzureDevOpsService.instance.deleteAttachment(
        widget.workItemId,
        att.id,
        expectedRev: detail.summary.rev,
        notificarInvolucrados: _notificarInvolucrados,
      );
      if (!mounted) return;
      _anyMutated = true;
      widget.onMutated?.call();
      AppToast.success('Adjunto eliminado');
      await _loadWorkItemDetail(silent: true);
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isRevisionConflict) {
        AppToast.warning(
          'Conflicto de revisión detectado. Recargando Work Item...',
        );
        await _loadWorkItemDetail(silent: true);
      } else if (e.isAuthError) {
        AppToast.error(e.message);
        await AzureDevOpsAuthDialog.show(context, renewalReason: e.message);
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(
        'Error al eliminar adjunto: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    } finally {
      if (mounted) {
        setState(() => _busyAttachmentId = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final ticketNum = widget.ticket.numeroSolicitud.trim();
    final wiTitle = (_detail?.summary.title ?? widget.workItemTitle ?? '')
        .trim();
    final subtitleParts = <String>[
      '#${widget.workItemId}',
      if (ticketNum.isNotEmpty) 'Pase $ticketNum',
      if (wiTitle.isNotEmpty) wiTitle,
    ];

    final existingAttachments = _detail?.attachments ?? const [];
    final pendingSelectableCount = _files
        .where(
          (f) => _fileStatuses[f.rutaCompleta] != _FileUploadStatus.uploaded,
        )
        .length;

    return QuickActionFloatingWindowShell(
      title: 'Subir archivos del pase a Azure',
      subtitle: subtitleParts.join(' · '),
      minimizedTitle: 'Adjuntos #${widget.workItemId}',
      minimizedBadge: _configuringSelection
          ? '${_selectedArtifactKeys.length}/${_allArtifacts.length}'
          : '${_selectedPaths.length}/${_files.length}',
      icon: Icons.cloud_upload_outlined,
      accentColor: const Color(0xFF0078D4),
      initialWidth: 740,
      initialHeight: 620,
      minWidth: 560,
      minHeight: 440,
      canClose: !_uploading,
      onClose: _closeDialog,
      headerExtraActions: [
        if (_isTempMode &&
            widget.selectBeforeGenerate &&
            !_configuringSelection &&
            !_generating &&
            !_uploading)
          Tooltip(
            message: 'Cambiar selección de artefactos',
            child: InkWell(
              key: const ValueKey('azure_upload_change_selection_btn'),
              onTap: _returnToArtifactSelection,
              borderRadius: BorderRadius.circular(5),
              child: const SizedBox(
                width: 28,
                height: 28,
                child: Icon(Icons.tune_rounded, size: 16, color: Colors.white),
              ),
            ),
          ),
        if (_isTempMode &&
            !_configuringSelection &&
            !_generating &&
            !_uploading)
          Tooltip(
            message: 'Regenerar archivos temporales del pase',
            child: InkWell(
              onTap: _generateTempFiles,
              borderRadius: BorderRadius.circular(5),
              child: const SizedBox(
                width: 28,
                height: 28,
                child: Icon(
                  Icons.autorenew_rounded,
                  size: 16,
                  color: Colors.white,
                ),
              ),
            ),
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1D1E23) : cs.surfaceContainerLow,
              border: Border(
                bottom: BorderSide(
                  color: isDark
                      ? const Color(0xFF333338)
                      : cs.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
            ),
            child: TabBar(
              controller: _tabController,
              isScrollable: false,
              labelStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
              unselectedLabelStyle: const TextStyle(fontSize: 12.5),
              tabs: [
                Tab(
                  height: 38,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.upload_file_rounded, size: 16),
                      const SizedBox(width: 6),
                      Text(
                        _configuringSelection
                            ? 'Archivos del pase (${_selectedArtifactKeys.length}/${_allArtifacts.length})'
                            : 'Archivos del pase (${_files.length})',
                      ),
                    ],
                  ),
                ),
                Tab(
                  height: 38,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.attach_file_rounded, size: 16),
                      const SizedBox(width: 6),
                      Text('En Azure (${existingAttachments.length})'),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildUploadTab(
                  cs,
                  isDark,
                  pendingSelectableCount: pendingSelectableCount,
                ),
                _buildExistingAttachmentsTab(cs, isDark, existingAttachments),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreGenerateSelectionView(ColorScheme cs, bool isDark) {
    final borderColor = cs.outlineVariant.withValues(alpha: 0.35);
    final selectedCount = _selectedArtifactKeys.length;
    final totalArtifacts = _allArtifacts.length;
    final extrasCount = (_includeExcel ? 1 : 0) + (_includeAuditScript ? 1 : 0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Banner de selección previa
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF202229) : cs.surfaceContainerLowest,
            border: Border(bottom: BorderSide(color: borderColor)),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.checklist_rounded,
                size: 16,
                color: Color(0xFF0078D4),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Selecciona los archivos del pase que deseas generar y subir al ticket #${widget.workItemId}.',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ),
        // Contenido scrollable con selector de artefactos y complementos
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DeployTicketArtifactSelectorPanel(
                  allArtifacts: _allArtifacts,
                  selectedArtifactKeys: _selectedArtifactKeys,
                  selectedCategoryFilter: _selectedCategoryFilter,
                  onCategoryFilterChanged: (category) {
                    setState(() => _selectedCategoryFilter = category);
                  },
                  onToggleItem: _toggleArtifactSelection,
                  onSelectAll: _selectAllArtifacts,
                  onDeselectAll: _deselectAllArtifacts,
                  maxListHeight: 245,
                ),
                const SizedBox(height: 12),
                // Complementos del pase
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF202229)
                        : cs.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: borderColor),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Complementos del pase',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurface,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 16,
                        runSpacing: 4,
                        children: [
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: () =>
                                setState(() => _includeExcel = !_includeExcel),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                                vertical: 2,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: Checkbox(
                                      value: _includeExcel,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      visualDensity: VisualDensity.compact,
                                      onChanged: (v) => setState(
                                        () => _includeExcel = v ?? false,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  const Icon(
                                    Icons.table_chart_outlined,
                                    size: 14,
                                    color: Colors.green,
                                  ),
                                  const SizedBox(width: 4),
                                  const Text(
                                    'Incluir Excel del pase',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: () => setState(
                              () => _includeAuditScript = !_includeAuditScript,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                                vertical: 2,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: Checkbox(
                                      value: _includeAuditScript,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      visualDensity: VisualDensity.compact,
                                      onChanged: (v) => setState(
                                        () => _includeAuditScript = v ?? false,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  const Icon(
                                    Icons.verified_user_outlined,
                                    size: 14,
                                    color: Colors.orange,
                                  ),
                                  const SizedBox(width: 4),
                                  const Text(
                                    'Incluir script de auditoría',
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
        // Footer de selección previa
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF1D1E23) : cs.surfaceContainerLow,
            border: Border(top: BorderSide(color: borderColor)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Seleccionados: $selectedCount/$totalArtifacts artefactos'
                  '${extrasCount > 0 ? ' + $extrasCount complemento${extrasCount == 1 ? '' : 's'}' : ''}',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 10),
              TextButton(
                onPressed: _closeDialog,
                child: const Text('Cancelar'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                key: const ValueKey('azure_upload_generate_continue_btn'),
                onPressed: _hasAnythingSelectedForGeneration
                    ? _generateTempFiles
                    : null,
                icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                label: const Text('Generar y continuar'),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF0078D4),
                  foregroundColor: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildUploadTab(
    ColorScheme cs,
    bool isDark, {
    required int pendingSelectableCount,
  }) {
    if (_configuringSelection) {
      return _buildPreGenerateSelectionView(cs, isDark);
    }

    if (_generating) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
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
                        _generateStep,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      '${(_generateProgress * 100).toInt()}%',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                        color: cs.primary,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: _generateProgress,
                  minHeight: 7,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 10),
                Text(
                  'Los archivos se están generando en una carpeta temporal '
                  'y se eliminarán automáticamente después de subirlos al ticket.',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_generateError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline_rounded, size: 38, color: cs.error),
                const SizedBox(height: 10),
                Text(
                  'No se pudieron generar los archivos del pase',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: cs.error,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 6),
                Text(
                  _generateError!,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.selectBeforeGenerate) ...[
                      OutlinedButton.icon(
                        onPressed: _returnToArtifactSelection,
                        icon: const Icon(Icons.tune_rounded, size: 16),
                        label: const Text('Cambiar selección'),
                      ),
                      const SizedBox(width: 10),
                    ],
                    FilledButton.icon(
                      onPressed: _generateTempFiles,
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('Reintentar generación'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    final selectedCount = _selectedPaths.length;
    final allUploaded =
        _files.isNotEmpty &&
        _files.every(
          (f) => _fileStatuses[f.rutaCompleta] == _FileUploadStatus.uploaded,
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Banner informativo + controles de selección
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF202229) : cs.surfaceContainerLowest,
            border: Border(
              bottom: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.35),
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    _isTempMode
                        ? Icons.auto_delete_outlined
                        : Icons.folder_copy_outlined,
                    size: 15,
                    color: cs.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _isTempMode
                          ? 'Archivos generados temporalmente: se eliminarán automáticamente al subir o cerrar.'
                          : 'Reutilizando los archivos recién exportados (no se eliminarán de tu carpeta destino).',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Text(
                    '$selectedCount de ${_files.length} seleccionados '
                    '(${_formatBytes(_selectedTotalBytes)})',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      if (_isTempMode && widget.selectBeforeGenerate)
                        TextButton.icon(
                          onPressed: _uploading
                              ? null
                              : _returnToArtifactSelection,
                          icon: const Icon(Icons.tune_rounded, size: 13),
                          label: const Text(
                            'Cambiar selección',
                            style: TextStyle(fontSize: 11.5),
                          ),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(0, 28),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      TextButton(
                        onPressed:
                            _uploading ||
                                pendingSelectableCount == 0 ||
                                selectedCount == pendingSelectableCount
                            ? null
                            : _selectAll,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 28),
                          visualDensity: VisualDensity.compact,
                        ),
                        child: const Text(
                          'Seleccionar todos',
                          style: TextStyle(fontSize: 11.5),
                        ),
                      ),
                      TextButton(
                        onPressed: _uploading || selectedCount == 0
                            ? null
                            : _selectNone,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 28),
                          visualDensity: VisualDensity.compact,
                        ),
                        child: const Text(
                          'Ninguno',
                          style: TextStyle(fontSize: 11.5),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),

        // Barra de progreso de subida activa
        if (_uploading)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            color: cs.primary.withValues(alpha: isDark ? 0.16 : 0.08),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Subiendo $_uploadIndex de $_uploadTotal: $_currentUploadFileName',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: _uploadTotal == 0 ? null : _uploadIndex / _uploadTotal,
                  minHeight: 5,
                  borderRadius: BorderRadius.circular(3),
                ),
              ],
            ),
          ),

        // Lista de archivos del pase con selección individual
        Expanded(
          child: _files.isEmpty
              ? Center(
                  child: Text(
                    'Este ticket no generó archivos para subir.',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: _files.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final file = _files[index];
                    final status =
                        _fileStatuses[file.rutaCompleta] ??
                        _FileUploadStatus.pending;
                    final errorMsg = _fileErrors[file.rutaCompleta];
                    final isSelected = _selectedPaths.contains(
                      file.rutaCompleta,
                    );
                    final isUploaded = status == _FileUploadStatus.uploaded;
                    final catVisual = _categoryVisual(file.categoria, cs);

                    return Material(
                      color: isUploaded
                          ? Colors.green.withValues(alpha: isDark ? 0.12 : 0.07)
                          : status == _FileUploadStatus.failed
                          ? cs.errorContainer.withValues(
                              alpha: isDark ? 0.22 : 0.35,
                            )
                          : (isDark
                                ? cs.surfaceContainerLow.withValues(alpha: 0.7)
                                : cs.surfaceContainerLowest),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: BorderSide(
                          color: isUploaded
                              ? Colors.green.withValues(alpha: 0.45)
                              : status == _FileUploadStatus.failed
                              ? cs.error.withValues(alpha: 0.5)
                              : isSelected
                              ? cs.primary.withValues(alpha: 0.45)
                              : cs.outlineVariant.withValues(alpha: 0.4),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: _uploading || isUploaded
                            ? null
                            : () {
                                setState(() {
                                  if (isSelected) {
                                    _selectedPaths.remove(file.rutaCompleta);
                                  } else {
                                    _selectedPaths.add(file.rutaCompleta);
                                  }
                                });
                              },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          child: Row(
                            children: [
                              Checkbox(
                                value: isUploaded ? true : isSelected,
                                onChanged: _uploading || isUploaded
                                    ? null
                                    : (val) {
                                        setState(() {
                                          if (val == true) {
                                            _selectedPaths.add(
                                              file.rutaCompleta,
                                            );
                                          } else {
                                            _selectedPaths.remove(
                                              file.rutaCompleta,
                                            );
                                          }
                                        });
                                      },
                                visualDensity: VisualDensity.compact,
                              ),
                              Icon(
                                _iconForFileName(file.nombreArchivo),
                                size: 18,
                                color: catVisual.color,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      file.nombreArchivo,
                                      style: const TextStyle(
                                        fontFamily: 'Consolas',
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    if (errorMsg != null)
                                      Text(
                                        errorMsg,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: cs.error,
                                        ),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: catVisual.color.withValues(
                                    alpha: 0.14,
                                  ),
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  catVisual.label,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: catVisual.color,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 62,
                                child: Text(
                                  _formatBytes(file.byteSize),
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              IconButton(
                                tooltip: isUploaded && _isTempMode
                                    ? 'Archivo temporal ya eliminado tras subir'
                                    : file.supportsTargetDiff
                                    ? 'Ver cambios ${AmbienteDiffResolver.formatDiffTargetShortLabel(file.targetAmbiente)} / contenido'
                                    : 'Ver contenido',
                                iconSize: 17,
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 28,
                                  minHeight: 28,
                                ),
                                onPressed:
                                    isUploaded &&
                                        _isTempMode &&
                                        !File(file.rutaCompleta).existsSync()
                                    ? null
                                    : () => _openLocalFilePreview(
                                        file,
                                        catVisual.label,
                                      ),
                                icon: Icon(
                                  file.supportsTargetDiff
                                      ? Icons.difference_outlined
                                      : Icons.visibility_outlined,
                                ),
                              ),
                              const SizedBox(width: 2),
                              _buildStatusIcon(status, cs),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),

        // Comentario opcional + notificación + acciones
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          decoration: BoxDecoration(
            color: isDark
                ? const Color(0xFF1D1E23)
                : cs.surfaceContainerLow.withValues(alpha: 0.7),
            border: Border(
              top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.45)),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              IgnorePointer(
                ignoring: _uploading,
                child: Opacity(
                  opacity: _uploading ? 0.6 : 1.0,
                  child: DevOpsMarkdownEditor(
                    title: 'Comentario del adjunto (opcional)',
                    icon: Icons.short_text_rounded,
                    controller: _commentCtrl,
                    hintText:
                        'Ej. Archivos del pase generados desde SirWeb (usa @ para mencionar o pega imágenes)...',
                    startInPreviewWhenNotEmpty: false,
                    minLines: 2,
                    maxLines: 4,
                    onUploadImage: (fileName, bytes) async {
                      try {
                        final uploaded = await AzureDevOpsService.instance
                            .uploadInlineAttachment(
                              fileName: fileName,
                              bytes: bytes,
                              workItemId: widget.workItemId,
                            );
                        return uploaded.url;
                      } catch (e) {
                        AppToast.error(
                          'Error subiendo imagen: ${e.toString().replaceFirst('Exception: ', '')}',
                        );
                        return null;
                      }
                    },
                    onChanged: () => setState(() {}),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  InkWell(
                    onTap: _uploading
                        ? null
                        : () => setState(
                            () => _notificarInvolucrados =
                                !_notificarInvolucrados,
                          ),
                    borderRadius: BorderRadius.circular(6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Checkbox(
                          value: _notificarInvolucrados,
                          onChanged: _uploading
                              ? null
                              : (v) => setState(
                                  () => _notificarInvolucrados = v ?? true,
                                ),
                          visualDensity: VisualDensity.compact,
                        ),
                        const Text(
                          'Notificar involucrados',
                          style: TextStyle(fontSize: 12),
                        ),
                        const SizedBox(width: 6),
                      ],
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      OutlinedButton(
                        onPressed: _uploading ? null : _closeDialog,
                        child: Text(allUploaded ? 'Cerrar' : 'Cancelar'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: _uploading || selectedCount == 0
                            ? null
                            : _uploadSelectedFiles,
                        icon: _uploading
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.cloud_upload_outlined, size: 16),
                        label: Text(
                          selectedCount == 0
                              ? 'Subir a Azure'
                              : 'Subir $selectedCount archivo${selectedCount == 1 ? '' : 's'}',
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildExistingAttachmentsTab(
    ColorScheme cs,
    bool isDark,
    List<AzureDevOpsAttachmentSummary> attachments,
  ) {
    if (_loadingDetail) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2.2));
    }
    if (_detailError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded, size: 32, color: cs.error),
              const SizedBox(height: 8),
              Text(
                _detailError!,
                style: TextStyle(fontSize: 12.5, color: cs.error),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _loadWorkItemDetail,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Reintentar'),
              ),
            ],
          ),
        ),
      );
    }

    if (attachments.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.attach_file_rounded,
              size: 34,
              color: cs.onSurfaceVariant.withValues(alpha: 0.45),
            ),
            const SizedBox(height: 8),
            Text(
              'Sin archivos adjuntos en este Work Item.',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: Row(
            children: [
              Text(
                'Adjuntos en Work Item #${widget.workItemId}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Recargar adjuntos',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                onPressed: _loadWorkItemDetail,
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            itemCount: attachments.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final att = attachments[index];
              final isBusy = _busyAttachmentId == att.id;
              final sizeLabel = _formatBytes(att.size ?? 0);
              final subtitleParts = <String>[
                if (att.size != null && att.size! > 0) sizeLabel,
                if ((att.comment ?? '').trim().isNotEmpty) att.comment!.trim(),
              ];

              return Material(
                color: isDark
                    ? cs.surfaceContainerLow.withValues(alpha: 0.7)
                    : cs.surfaceContainerLowest,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: BorderSide(
                    color: cs.outlineVariant.withValues(
                      alpha: isDark ? 0.35 : 0.55,
                    ),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: att.id.isEmpty || isBusy
                      ? null
                      : () => showAzureDevOpsAttachmentPreviewDialog(
                          context,
                          attachment: att,
                          project: _detail?.summary.project,
                        ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _iconForFileName(att.fileName),
                          size: 20,
                          color: cs.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                att.fileName.isNotEmpty
                                    ? att.fileName
                                    : '(sin nombre)',
                                style: const TextStyle(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w600,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (subtitleParts.isNotEmpty)
                                Text(
                                  subtitleParts.join(' · '),
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: cs.onSurfaceVariant,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                        if (isBusy)
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 8),
                            child: SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        else ...[
                          IconButton(
                            tooltip: 'Vista previa',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(
                              Icons.visibility_outlined,
                              size: 17,
                            ),
                            onPressed: att.id.isEmpty
                                ? null
                                : () => showAzureDevOpsAttachmentPreviewDialog(
                                    context,
                                    attachment: att,
                                    project: _detail?.summary.project,
                                  ),
                          ),
                          IconButton(
                            tooltip: 'Descargar',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.download_rounded, size: 17),
                            onPressed: att.id.isEmpty
                                ? null
                                : () => _downloadAttachment(att),
                          ),
                          IconButton(
                            tooltip: 'Eliminar',
                            visualDensity: VisualDensity.compact,
                            icon: Icon(
                              Icons.delete_outline_rounded,
                              size: 17,
                              color: cs.error,
                            ),
                            onPressed: att.id.isEmpty
                                ? null
                                : () => _deleteAttachment(att),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildStatusIcon(_FileUploadStatus status, ColorScheme cs) {
    switch (status) {
      case _FileUploadStatus.pending:
        return SizedBox(
          width: 18,
          height: 18,
          child: Icon(
            Icons.schedule_rounded,
            size: 15,
            color: cs.onSurfaceVariant.withValues(alpha: 0.45),
          ),
        );
      case _FileUploadStatus.uploading:
        return const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case _FileUploadStatus.uploaded:
        return const SizedBox(
          width: 18,
          height: 18,
          child: Icon(
            Icons.check_circle_rounded,
            size: 16,
            color: Colors.green,
          ),
        );
      case _FileUploadStatus.failed:
        return SizedBox(
          width: 18,
          height: 18,
          child: Icon(Icons.error_rounded, size: 16, color: cs.error),
        );
    }
  }

  static ({String label, Color color}) _categoryVisual(
    String categoria,
    ColorScheme cs,
  ) {
    switch (categoria.toUpperCase()) {
      case 'EXCEL':
        return (label: 'XLSX', color: Colors.green.shade700);
      case 'SCRIPT_AUDITORIA':
        return (label: 'AUDITORÍA', color: Colors.amber.shade800);
      case 'RSQL':
        return (label: 'RSQL', color: Colors.deepPurple.shade400);
      case 'RN':
        return (label: 'RN', color: Colors.teal.shade600);
      case 'PCK':
        return (label: 'PCK', color: Colors.indigo.shade400);
      case 'BLK':
        return (label: 'BLK', color: Colors.orange.shade700);
      default:
        return (
          label: categoria.isEmpty ? 'SQL' : categoria.toUpperCase(),
          color: cs.primary,
        );
    }
  }

  static IconData _iconForFileName(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.xlsx') || lower.endsWith('.xls')) {
      return Icons.table_chart_rounded;
    }
    if (lower.startsWith('pase_script_')) {
      return Icons.verified_rounded;
    }
    if (lower.endsWith('.sql') ||
        lower.endsWith('.pls') ||
        lower.endsWith('.pks') ||
        lower.endsWith('.pkb')) {
      return Icons.code_rounded;
    }
    if (lower.endsWith('.pdf')) return Icons.picture_as_pdf_outlined;
    if (lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.webp')) {
      return Icons.image_outlined;
    }
    return Icons.description_outlined;
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
}

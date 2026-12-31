import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/azure_devops_models.dart';
import '../../models/mesa_ayuda_closure_info.dart';
import '../../services/azure_devops_auth_service.dart';
import '../../services/azure_devops_service.dart';
import '../../services/devops_user_mention_service.dart';
import '../../services/notification_service.dart';
import '../app_toast.dart';
import '../copilot/work_item_copilot_dialog.dart';
import '../floating_window.dart' show showFloatingDialog;
import 'azure_devops_attachment_preview_dialog.dart';
import 'azure_devops_auth_dialog.dart';
import 'azure_devops_work_item_window.dart';
import 'devops_markdown_editor.dart';
import 'devops_markdown_view.dart';
import 'devops_mention_utils.dart';
import 'mesa_ayuda_closure_dialog.dart';

/// Panel embebible de detalle y acciones de un Work Item de Azure DevOps.
///
/// Muestra descripción, metadatos, cambio de estado con `expectedRev`,
/// edición PATCH (asignado/desasignar, tags, iteración, área, prioridad,
/// campos adicionales JSON), comentarios, relaciones y builds/releases.
class AzureDevOpsWorkItemPanel extends StatefulWidget {
  final int workItemId;
  final String? ticketDespliegueId;
  final List<String> knownStates;
  final int initialTabIndex;
  final VoidCallback? onMutated;
  final VoidCallback? onOpenLocalTicket;
  final ValueChanged<int>? onExpandToModal;
  final bool isExpandedWindow;

  const AzureDevOpsWorkItemPanel({
    super.key,
    required this.workItemId,
    this.ticketDespliegueId,
    this.knownStates = const [],
    this.initialTabIndex = 0,
    this.onMutated,
    this.onOpenLocalTicket,
    this.onExpandToModal,
    this.isExpandedWindow = false,
  });

  @override
  State<AzureDevOpsWorkItemPanel> createState() =>
      _AzureDevOpsWorkItemPanelState();
}

class _AzureDevOpsWorkItemPanelState extends State<AzureDevOpsWorkItemPanel>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  StreamSubscription? _eventsSub;

  AzureDevOpsWorkItemDetail? _detail;
  AzureDevOpsWorkItemTypeMetadata? _metadata;
  AzureDevOpsPipelinesPaseResult? _pipelines;
  String? _pipelinesWarning;
  AzureDevOpsWorkItemHistoryResult? _history;
  String? _historyPersonFilter;
  bool _historyImportantOnly = true;

  bool _loading = true;
  bool _submitting = false;
  bool _uploadingAttachment = false;
  String? _busyAttachmentId;
  int? _deletingCommentId;
  String? _error;

  // Formulario Cambio de Estado
  final TextEditingController _estadoCtrl = TextEditingController();
  final TextEditingController _motivoCtrl = TextEditingController();
  final TextEditingController _estadoComentarioCtrl = TextEditingController();
  bool _notificarEstado = true;

  // Formulario Comentario
  final TextEditingController _comentarioCtrl = TextEditingController();
  final FocusNode _comentarioFocusNode = FocusNode();
  bool _notificarComentario = true;
  bool _commentComposerMaximized = false;
  // 'estado' | 'auditoria' | 'descripcion' | 'criterios' | 'resolucion' | 'certificacion' | null
  String? _maximizedDetailEditor;
  bool _attachmentCommentMaximized = false;

  // Rastreadores de menciones `@usuario` para cada compositor de comentarios
  final DevOpsMentionTracker _commentMentionTracker = DevOpsMentionTracker();
  final DevOpsMentionTracker _stateCommentMentionTracker =
      DevOpsMentionTracker();
  final DevOpsMentionTracker _patchCommentMentionTracker =
      DevOpsMentionTracker();
  final DevOpsMentionTracker _attachCommentMentionTracker =
      DevOpsMentionTracker();

  List<AzureDevOpsIdentity> get _localMentionSuggestions =>
      buildLocalMentionsFromWorkItem(
        summary: _detail?.summary,
        comments: _detail?.comments ?? const [],
      );

  Future<List<AzureDevOpsIdentity>> _searchMentions(String query) {
    final project = _detail?.summary.project;
    return AzureDevOpsService.instance.searchMentionIdentities(
      query: query,
      project: project,
    );
  }

  // Secciones colapsables en la pestaña Detalle
  static const List<String> _kDetailSectionIds = [
    'resumen',
    'estado',
    'contenido',
    'propiedades',
    'otros',
  ];
  final Set<String> _collapsedSections = {'otros'};

  // Formulario PATCH inline (contenido Markdown, campos dinámicos, asignación, tags)
  final TextEditingController _descripcionCtrl = TextEditingController();
  final TextEditingController _criteriosAceptacionCtrl =
      TextEditingController();
  final TextEditingController _systemInfoCtrl = TextEditingController();
  final TextEditingController _reproStepsCtrl = TextEditingController();
  final TextEditingController _resolucionCtrl = TextEditingController();
  final TextEditingController _certificacionCtrl = TextEditingController();
  bool? _certificacionBoolValue;

  String _origDescripcion = '';
  String _origCriteriosAceptacion = '';
  String _origSystemInfo = '';
  String _origReproSteps = '';
  String _origResolucion = '';
  String _origCertificacion = '';
  bool? _origCertificacionBool;
  bool _origAcWasHtml = true;
  bool _origSystemInfoWasHtml = true;
  bool _origReproStepsWasHtml = true;
  bool _origResWasHtml = false;
  bool _origCertWasHtml = false;

  /// Registra los `workItemId` a los que ya se les auto-mostró el diálogo de
  /// cierre técnico de Mesa de Ayuda en esta sesión del panel.
  final Set<int> _autoPromptedMesaAyudaIds = {};

  /// Datos de cierre técnico de Mesa de Ayuda capturados al seleccionar un
  /// estado cerrado/hecho en el combobox, pendientes de aplicarse al confirmar.
  MesaAyudaClosureData? _pendingMesaAyudaClosure;

  // Formulario Adjuntos
  final TextEditingController _adjuntoComentarioCtrl = TextEditingController();
  bool _notificarAdjunto = true;

  final TextEditingController _asignadoCtrl = TextEditingController();
  bool _clearAsignado = false;
  final TextEditingController _agregarTagsCtrl = TextEditingController();
  final TextEditingController _quitarTagsCtrl = TextEditingController();
  final TextEditingController _iterationCtrl = TextEditingController();
  final TextEditingController _areaCtrl = TextEditingController();
  final TextEditingController _prioridadCtrl = TextEditingController();
  final TextEditingController _camposAdicionalesCtrl = TextEditingController();
  final TextEditingController _patchComentarioCtrl = TextEditingController();
  bool _notificarPatch = true;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 5,
      initialIndex: widget.initialTabIndex.clamp(0, 4),
      vsync: this,
    );
    _comentarioCtrl.addListener(_onComposerTextChanged);
    _loadAll();
    _eventsSub = NotificationService.instance.azureDevOpsEventsController.stream
        .listen((notif) {
          final eventWiId = NotificationService.extractWorkItemId(notif);
          if (eventWiId == null || eventWiId == widget.workItemId) {
            if (mounted && !_submitting) {
              _loadAll(silent: true);
            }
          }
        });
  }

  @override
  void didUpdateWidget(covariant AzureDevOpsWorkItemPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.workItemId != widget.workItemId) {
      _pendingMesaAyudaClosure = null;
      _historyPersonFilter = null;
      _loadAll();
    }
  }

  void _onComposerTextChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _eventsSub?.cancel();
    _tabController.dispose();
    _comentarioFocusNode.dispose();
    _comentarioCtrl.removeListener(_onComposerTextChanged);
    _estadoCtrl.dispose();
    _motivoCtrl.dispose();
    _estadoComentarioCtrl.dispose();
    _comentarioCtrl.dispose();
    _descripcionCtrl.dispose();
    _criteriosAceptacionCtrl.dispose();
    _systemInfoCtrl.dispose();
    _reproStepsCtrl.dispose();
    _resolucionCtrl.dispose();
    _certificacionCtrl.dispose();
    _adjuntoComentarioCtrl.dispose();
    _asignadoCtrl.dispose();
    _agregarTagsCtrl.dispose();
    _quitarTagsCtrl.dispose();
    _iterationCtrl.dispose();
    _areaCtrl.dispose();
    _prioridadCtrl.dispose();
    _camposAdicionalesCtrl.dispose();
    _patchComentarioCtrl.dispose();
    super.dispose();
  }

  bool get _supportsPriority => _metadata?.supportsPriority ?? true;

  List<int> get _allowedPriorities {
    final meta = _metadata;
    if (meta == null) return const [];
    if (meta.priorityField?.allowedValues.isEmpty ?? true) return const [];
    return meta.allowedPriorityValues;
  }

  Widget _buildPriorityInput(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final allowed = _allowedPriorities;
    if (allowed.isEmpty) {
      return TextField(
        key: const ValueKey('wi_panel_priority_field'),
        controller: _prioridadCtrl,
        keyboardType: TextInputType.number,
        onChanged: (_) => setState(() {}),
        decoration: _styledInputDecoration(context, labelText: 'Prioridad'),
      );
    }

    final current = int.tryParse(_prioridadCtrl.text.trim());
    final options = <int>[...allowed];
    final hasInvalidCurrent = current != null && !options.contains(current);
    if (hasInvalidCurrent) {
      options.insert(0, current);
    }

    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          onPressed: () => setState(() => _prioridadCtrl.text = ''),
          child: const Text('—', style: TextStyle(fontSize: 12.5)),
        ),
        for (final val in options)
          MenuItemButton(
            onPressed: () => setState(() => _prioridadCtrl.text = '$val'),
            leadingIcon: allowed.contains(val)
                ? Icon(
                    current == val
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 15,
                    color: current == val ? cs.primary : cs.onSurfaceVariant,
                  )
                : Icon(Icons.warning_amber_rounded, size: 15, color: cs.error),
            child: Text(
              allowed.contains(val) ? '$val' : '$val (no válido)',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: current == val ? FontWeight.w700 : FontWeight.w500,
                color: allowed.contains(val) ? cs.onSurface : cs.error,
              ),
            ),
          ),
      ],
      builder: (context, controller, child) {
        final label = current == null
            ? '—'
            : (hasInvalidCurrent ? '$current (no válido)' : '$current');
        return InkWell(
          key: const ValueKey('wi_panel_priority_dropdown'),
          borderRadius: BorderRadius.circular(10),
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: InputDecorator(
            decoration: _styledInputDecoration(context, labelText: 'Prioridad')
                .copyWith(
                  errorText: hasInvalidCurrent
                      ? 'Valor fuera de los permitidos (${allowed.join(", ")})'
                      : null,
                  suffixIcon: Icon(
                    Icons.arrow_drop_down_rounded,
                    color: hasInvalidCurrent ? cs.error : cs.onSurfaceVariant,
                  ),
                ),
            child: Row(
              children: [
                if (hasInvalidCurrent) ...[
                  Icon(Icons.warning_amber_rounded, size: 15, color: cs.error),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: hasInvalidCurrent
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: hasInvalidCurrent ? cs.error : cs.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Resuelve la definición de un campo dinámico desde metadata o desde `extraFields` del detalle.
  AzureDevOpsWorkItemFieldDefinition? _resolveField({
    required AzureDevOpsWorkItemFieldDefinition? Function(
      AzureDevOpsWorkItemTypeMetadata meta,
    )
    fromMetadata,
    required List<String> fallbackExactKeys,
    required List<String> fallbackKeywords,
    required String fallbackDisplayName,
    String? fallbackType,
  }) {
    final meta = _metadata;
    if (meta != null) {
      final found = fromMetadata(meta);
      if (found != null) return found;
    }

    final detail = _detail;
    if (detail != null) {
      for (final key in fallbackExactKeys) {
        if (detail.readExtraField(key) != null) {
          return AzureDevOpsWorkItemFieldDefinition(
            referenceName: key,
            name: fallbackDisplayName,
            type: fallbackType,
          );
        }
      }
      for (final entry in detail.extraFields.entries) {
        final k = entry.key.toLowerCase();
        if (fallbackKeywords.any((kw) => k.contains(kw))) {
          return AzureDevOpsWorkItemFieldDefinition(
            referenceName: entry.key,
            name: fallbackDisplayName,
            type: fallbackType,
          );
        }
      }
    }

    return null;
  }

  AzureDevOpsWorkItemFieldDefinition? get _acceptanceCriteriaField =>
      _resolveField(
        fromMetadata: (m) => m.acceptanceCriteriaField,
        fallbackExactKeys: const ['Microsoft.VSTS.Common.AcceptanceCriteria'],
        fallbackKeywords: const ['acceptancecriteria', 'aceptacion'],
        fallbackDisplayName: 'Criterios de Aceptación',
        fallbackType: 'html',
      );

  /// Campo `System Info` resuelto por metadata o por presencia en `extraFields`.
  /// Para Work Items de tipo Mesa de Ayuda, se habilita como fallback estándar
  /// (`Microsoft.VSTS.TCM.SystemInfo`) incluso si aún viene vacío.
  AzureDevOpsWorkItemFieldDefinition? get _systemInfoField {
    final resolved = _resolveField(
      fromMetadata: (m) => m.systemInfoField,
      fallbackExactKeys: const [
        kDefaultSystemInfoFieldRef,
        'Custom.SystemInfo',
      ],
      fallbackKeywords: const ['systeminfo', 'system info'],
      fallbackDisplayName: 'System Info',
      fallbackType: 'html',
    );
    if (resolved != null) return resolved;
    final wiType = _detail?.summary.workItemType ?? _metadata?.workItemType;
    if (isMesaDeAyudaWorkItemType(wiType)) {
      return const AzureDevOpsWorkItemFieldDefinition(
        referenceName: kDefaultSystemInfoFieldRef,
        name: 'System Info',
        type: 'html',
      );
    }
    return null;
  }

  /// Campo `Repro Steps` resuelto por metadata o por presencia en `extraFields`.
  AzureDevOpsWorkItemFieldDefinition? get _reproStepsField => _resolveField(
    fromMetadata: (m) => m.reproStepsField,
    fallbackExactKeys: const ['Microsoft.VSTS.TCM.ReproSteps'],
    fallbackKeywords: const ['reprosteps', 'repro steps'],
    fallbackDisplayName: 'Pasos para reproducir',
    fallbackType: 'html',
  );

  /// Indica si se debe mostrar el editor de Descripción.
  /// Cuando no hay metadata o el WI ya trae descripción, siempre se muestra;
  /// cuando hay metadata con campos declarados, solo si el tipo incluye `System.Description`.
  bool get _shouldShowDescriptionField {
    final meta = _metadata;
    if (meta == null || meta.fields.isEmpty) return true;
    if (meta.descriptionField != null) return true;
    return (_detail?.description ?? '').trim().isNotEmpty;
  }

  /// Indica si se debe mostrar el editor de Criterios de Aceptación.
  /// Si la metadata del tipo de WI declara campos y NO incluye Criterios de
  /// Aceptación (ni viene con valor), se oculta para reflejar el tipo real.
  bool get _shouldShowAcceptanceCriteriaField {
    if (_acceptanceCriteriaField != null) return true;
    final meta = _metadata;
    if (meta != null && meta.fields.isNotEmpty) return false;
    return true;
  }

  AzureDevOpsWorkItemFieldDefinition get _effectiveAcceptanceCriteriaField =>
      _acceptanceCriteriaField ??
      const AzureDevOpsWorkItemFieldDefinition(
        referenceName: 'Microsoft.VSTS.Common.AcceptanceCriteria',
        name: 'Criterios de Aceptación',
        type: 'html',
      );

  String get _currentSystemInfoRaw {
    final detail = _detail;
    if (detail == null) return '';
    final fieldRef = resolveSystemInfoFieldReferenceName(
      metadata: _metadata,
      detail: detail,
    );
    return detail.readExtraField(fieldRef)?.toString() ?? '';
  }

  bool get _needsMesaAyudaClosureNow {
    final detail = _detail;
    if (detail == null) return false;
    return isMesaDeAyudaWorkItemType(detail.summary.workItemType) &&
        isClosedOrDoneState(detail.summary.state) &&
        !hasMesaAyudaClosureText(_currentSystemInfoRaw);
  }

  AzureDevOpsWorkItemFieldDefinition? get _resolutionField => _resolveField(
    fromMetadata: (m) => m.resolutionField,
    fallbackExactKeys: const [
      'Microsoft.VSTS.Common.Resolution',
      'Custom.Resolucion',
      'Custom.Resolution',
    ],
    fallbackKeywords: const ['resolucion', 'resolution'],
    fallbackDisplayName: 'Resolución',
    fallbackType: 'html',
  );

  AzureDevOpsWorkItemFieldDefinition? get _certificationField => _resolveField(
    fromMetadata: (m) => m.certificationField,
    fallbackExactKeys: const [
      'Custom.Certificacion',
      'Custom.Certification',
      'Custom.CertificacionQA',
    ],
    fallbackKeywords: const ['certificacion', 'certification', 'certificado'],
    fallbackDisplayName: 'Certificación',
    fallbackType: 'html',
  );

  Future<void> _loadAll({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final detailFuture = AzureDevOpsService.instance.getWorkItemDetail(
        widget.workItemId,
        incluirComentarios: true,
      );
      final metadataFuture = AzureDevOpsService.instance
          .getWorkItemMetadata(widget.workItemId)
          .then<AzureDevOpsWorkItemTypeMetadata?>((m) => m)
          .catchError((Object _) => null);
      final pipelinesFuture = AzureDevOpsService.instance
          .getPipelinesPase(
            workItemId: widget.workItemId,
            incluirReleases: true,
          )
          .then<({AzureDevOpsPipelinesPaseResult? data, String? warn})>(
            (res) => (data: res, warn: null),
          )
          .catchError(
            (Object e) => (
              data: null,
              warn: e.toString().replaceFirst('Exception: ', ''),
            ),
          );
      final historyFuture = AzureDevOpsService.instance
          .getWorkItemHistory(widget.workItemId)
          .then<({AzureDevOpsWorkItemHistoryResult? data, String? warn})>(
            (res) => (data: res, warn: null),
          )
          .catchError(
            (Object e) => (
              data: null,
              warn: e.toString().replaceFirst('Exception: ', ''),
            ),
          );

      final detail = await detailFuture;
      var metadata = await metadataFuture;
      final pipeRes = await pipelinesFuture;
      final histRes = await historyFuture;
      final resolvedHistory = histRes.data != null
          ? histRes.data!.mergeWithDetail(detail)
          : AzureDevOpsWorkItemHistoryResult.fallbackFromDetail(detail);
      DevOpsUserMentionService.instance.registerFromWorkItemDetail(
        detail,
        participants: resolvedHistory.participants,
      );

      if ((metadata == null || metadata.states.isEmpty) &&
          detail.summary.workItemType.trim().isNotEmpty) {
        try {
          final resolvedProject = resolveAzureDevOpsProjectName(
            project: detail.summary.project,
            areaPath: detail.summary.areaPath,
            url: detail.summary.webUrl,
          );
          metadata = await AzureDevOpsService.instance.getWorkItemTypeMetadata(
            workItemType: detail.summary.workItemType,
            project: resolvedProject,
          );
        } catch (_) {
          // Silencioso: fallback al comportamiento estándar.
        }
      }

      if (!mounted) return;
      setState(() {
        _detail = detail;
        if (metadata != null) {
          _metadata = metadata;
        }
        _pipelines = pipeRes.data;
        _pipelinesWarning = pipeRes.warn;
        _history = resolvedHistory;
        _loading = false;
        _error = null;
        _syncFormDefaults(detail.summary, detail: detail);
      });
      if (!silent &&
          _needsMesaAyudaClosureNow &&
          !_autoPromptedMesaAyudaIds.contains(detail.summary.id)) {
        _autoPromptedMesaAyudaIds.add(detail.summary.id);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _openMesaAyudaClosureStandalone();
          }
        });
      }
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
      if (e.isAuthError) {
        _promptAuthRenewal(e.message);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _syncFormDefaults(
    AzureDevOpsWorkItemSummary summary, {
    AzureDevOpsWorkItemDetail? detail,
  }) {
    _estadoCtrl.text = summary.state;
    _asignadoCtrl.text = summary.assignedToEmail ?? summary.assignedTo ?? '';
    _clearAsignado = false;
    _iterationCtrl.text = summary.iterationPath ?? '';
    _areaCtrl.text = summary.areaPath ?? '';
    _prioridadCtrl.text = summary.priority?.toString() ?? '';

    if (detail != null) {
      _origDescripcion = normalizeDevOpsRichTextToMarkdown(
        detail.description ?? '',
      );
      _descripcionCtrl.text = _origDescripcion;

      final acField = _effectiveAcceptanceCriteriaField;
      final acRaw =
          detail.readExtraField(acField.referenceName)?.toString() ?? '';
      _origAcWasHtml =
          (acField.type?.toLowerCase() == 'html') ||
          acField.type == null ||
          containsDevOpsHtml(acRaw);
      _origCriteriosAceptacion = normalizeDevOpsRichTextToMarkdown(acRaw);
      _criteriosAceptacionCtrl.text = _origCriteriosAceptacion;

      final sysInfoField = _systemInfoField;
      final sysInfoRaw = sysInfoField != null
          ? detail.readExtraField(sysInfoField.referenceName)?.toString() ?? ''
          : '';
      _origSystemInfoWasHtml = isSystemInfoHtmlField(
        metadata: _metadata,
        existingRaw: sysInfoRaw,
      );
      _origSystemInfo = normalizeDevOpsRichTextToMarkdown(sysInfoRaw);
      _systemInfoCtrl.text = _origSystemInfo;

      final reproField = _reproStepsField;
      final reproRaw = reproField != null
          ? detail.readExtraField(reproField.referenceName)?.toString() ?? ''
          : '';
      _origReproStepsWasHtml =
          (reproField?.type?.toLowerCase() == 'html') ||
          reproField?.type == null ||
          containsDevOpsHtml(reproRaw);
      _origReproSteps = normalizeDevOpsRichTextToMarkdown(reproRaw);
      _reproStepsCtrl.text = _origReproSteps;

      final resField = _resolutionField;
      final resRaw = resField != null
          ? detail.readExtraField(resField.referenceName)?.toString() ?? ''
          : '';
      _origResWasHtml =
          (resField?.type?.toLowerCase() == 'html') ||
          containsDevOpsHtml(resRaw);
      _origResolucion = normalizeDevOpsRichTextToMarkdown(resRaw);
      _resolucionCtrl.text = _origResolucion;

      final certField = _certificationField;
      final certRawVal = certField != null
          ? detail.readExtraField(certField.referenceName)
          : null;
      if (certField != null && certField.isBoolean) {
        final boolVal = certRawVal is bool
            ? certRawVal
            : (certRawVal?.toString().toLowerCase() == 'true');
        _origCertificacionBool = certRawVal == null ? null : boolVal;
        _certificacionBoolValue = _origCertificacionBool;
        _origCertificacion = '';
        _certificacionCtrl.text = '';
        _origCertWasHtml = false;
      } else {
        final certRaw = certRawVal?.toString() ?? '';
        _origCertWasHtml =
            (certField?.type?.toLowerCase() == 'html') ||
            containsDevOpsHtml(certRaw);
        final certText = normalizeDevOpsRichTextToMarkdown(certRaw);
        _origCertificacion = certText;
        _certificacionCtrl.text = certText;
        _origCertificacionBool = null;
        _certificacionBoolValue = null;
      }
    }
  }

  bool get _hasPendingFieldChanges {
    final detail = _detail;
    if (detail == null) return false;
    final s = detail.summary;

    final origAsignado = s.assignedToEmail ?? s.assignedTo ?? '';
    if (_clearAsignado || _asignadoCtrl.text.trim() != origAsignado) {
      return true;
    }
    if (_agregarTagsCtrl.text.trim().isNotEmpty ||
        _quitarTagsCtrl.text.trim().isNotEmpty ||
        _camposAdicionalesCtrl.text.trim().isNotEmpty) {
      return true;
    }
    final newIter = _iterationCtrl.text.trim();
    if (newIter.isNotEmpty && newIter != (s.iterationPath ?? '')) return true;
    final newArea = _areaCtrl.text.trim();
    if (newArea.isNotEmpty && newArea != (s.areaPath ?? '')) return true;
    final prioText = _prioridadCtrl.text.trim();
    if (prioText.isNotEmpty) {
      final parsed = int.tryParse(prioText);
      if (parsed != null && parsed != s.priority) return true;
    }
    if (_shouldShowDescriptionField &&
        _descripcionCtrl.text != _origDescripcion) {
      return true;
    }
    if (_shouldShowAcceptanceCriteriaField &&
        _criteriosAceptacionCtrl.text != _origCriteriosAceptacion) {
      return true;
    }
    if (_systemInfoField != null && _systemInfoCtrl.text != _origSystemInfo) {
      return true;
    }
    if (_reproStepsField != null && _reproStepsCtrl.text != _origReproSteps) {
      return true;
    }
    if (_resolutionField != null && _resolucionCtrl.text != _origResolucion) {
      return true;
    }
    final certField = _certificationField;
    if (certField != null) {
      if (certField.isBoolean) {
        if (_certificacionBoolValue != _origCertificacionBool &&
            _certificacionBoolValue != null) {
          return true;
        }
      } else if (_certificacionCtrl.text != _origCertificacion) {
        return true;
      }
    }
    return false;
  }

  void _discardFieldChanges() {
    final detail = _detail;
    if (detail == null) return;
    setState(() {
      _agregarTagsCtrl.clear();
      _quitarTagsCtrl.clear();
      _camposAdicionalesCtrl.clear();
      _patchComentarioCtrl.clear();
      _syncFormDefaults(detail.summary, detail: detail);
    });
  }

  Future<void> _promptAuthRenewal(String reason) async {
    final renewed = await AzureDevOpsAuthDialog.show(
      context,
      renewalReason: reason,
    );
    if (renewed && mounted) {
      _loadAll();
    }
  }

  Future<void> _openExternalUrl(String? rawUrl) async {
    final trimmed = rawUrl?.trim() ?? '';
    if (trimmed.isEmpty) return;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return;
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _openMesaAyudaClosureStandalone() async {
    final detail = _detail;
    if (detail == null || _submitting) return;
    final sysField = _systemInfoField;
    final fieldLabel = sysField != null && sysField.name.isNotEmpty
        ? sysField.name
        : 'System Info';

    final res = await showMesaAyudaClosureDialog(
      context,
      workItemId: detail.summary.id,
      workItemTitle: detail.summary.title,
      targetState: detail.summary.state,
      existingSystemInfo: _currentSystemInfoRaw,
      systemInfoFieldLabel: fieldLabel,
      isTransitioningState: false,
    );
    if (!mounted || res == null || !res.shouldSave) return;

    setState(() => _submitting = true);
    try {
      final fieldRef = resolveSystemInfoFieldReferenceName(
        metadata: _metadata,
        detail: detail,
      );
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
        detail.summary.id,
        ticketDespliegueId: widget.ticketDespliegueId,
        camposAdicionalesJson: {fieldRef: merged},
        expectedRev: detail.summary.rev,
        notificarInvolucrados: _notificarPatch,
      );
      if (!mounted) return;
      final nextExtra = Map<String, dynamic>.from(detail.extraFields);
      nextExtra[fieldRef] = merged;
      final nextDetail = detail.copyWith(
        summary: updated,
        extraFields: nextExtra,
      );
      setState(() {
        _detail = nextDetail;
        _syncFormDefaults(updated, detail: nextDetail);
      });
      AppToast.success('Detalle técnico guardado en $fieldLabel.');
      widget.onMutated?.call();
      unawaited(_loadAll(silent: true));
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isRevisionConflict) {
        AppToast.warning(
          'Conflicto de revisión detectado. Recargando Work Item...',
        );
        await _loadAll();
      } else if (e.isAuthError) {
        AppToast.error(e.message);
        await _promptAuthRenewal(e.message);
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _onStateSelected(String newState) async {
    final detail = _detail;
    final previousState = _estadoCtrl.text;
    setState(() => _estadoCtrl.text = newState);

    if (detail == null ||
        !isMesaDeAyudaWorkItemType(detail.summary.workItemType) ||
        !isClosedOrDoneState(newState) ||
        hasMesaAyudaClosureText(_currentSystemInfoRaw) ||
        _pendingMesaAyudaClosure != null) {
      return;
    }

    final sysField = _systemInfoField;
    final fieldLabel = sysField != null && sysField.name.isNotEmpty
        ? sysField.name
        : 'System Info';
    final closureRes = await showMesaAyudaClosureDialog(
      context,
      workItemId: detail.summary.id,
      workItemTitle: detail.summary.title,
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

  Future<void> _submitStateChange() async {
    final detail = _detail;
    if (detail == null) return;
    final nuevoEstado = _estadoCtrl.text.trim();
    if (nuevoEstado.isEmpty) {
      AppToast.warning('Indica el nuevo estado del Work Item.');
      return;
    }

    final MesaAyudaClosureData? pendingClosureData =
        (isMesaDeAyudaWorkItemType(detail.summary.workItemType) &&
            isClosedOrDoneState(nuevoEstado) &&
            !hasMesaAyudaClosureText(_currentSystemInfoRaw))
        ? _pendingMesaAyudaClosure
        : null;

    setState(() => _submitting = true);
    try {
      var workingDetail = detail;
      int expectedRev = detail.summary.rev;
      if (pendingClosureData != null) {
        final fieldRef = resolveSystemInfoFieldReferenceName(
          metadata: _metadata,
          detail: workingDetail,
        );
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
          detail.summary.id,
          ticketDespliegueId: widget.ticketDespliegueId,
          camposAdicionalesJson: {fieldRef: merged},
          expectedRev: expectedRev,
          notificarInvolucrados: false,
        );
        if (!mounted) return;
        expectedRev = patched.rev;
        final nextExtra = Map<String, dynamic>.from(workingDetail.extraFields);
        nextExtra[fieldRef] = merged;
        workingDetail = workingDetail.copyWith(
          summary: patched,
          extraFields: nextExtra,
        );
        _pendingMesaAyudaClosure = null;
      }

      final rawStateComment = _estadoComentarioCtrl.text.trim();
      final htmlStateComment = rawStateComment.isEmpty
          ? null
          : await formatTrackedDevOpsCommentToHtml(
              rawStateComment,
              tracker: _stateCommentMentionTracker,
              project: resolveAzureDevOpsProjectName(
                project: detail.summary.project,
                areaPath: detail.summary.areaPath,
                url: detail.summary.webUrl,
              ),
              mentionUsers: DevOpsUserMentionService.mentionsFromDetail(
                detail,
                participants: _history?.participants,
              ),
            );

      final updated = await AzureDevOpsService.instance.cambiarEstado(
        workItemId: detail.summary.id,
        ticketDespliegueId: widget.ticketDespliegueId,
        nuevoEstado: nuevoEstado,
        motivo: _motivoCtrl.text,
        comentario: htmlStateComment,
        expectedRev: expectedRev,
        notificarInvolucrados: _notificarEstado,
      );
      if (!mounted) return;
      _motivoCtrl.clear();
      _estadoComentarioCtrl.clear();
      _stateCommentMentionTracker.clear();
      final nextDetail = workingDetail.copyWith(summary: updated);
      setState(() {
        if (_maximizedDetailEditor == 'estado') {
          _maximizedDetailEditor = null;
        }
        _detail = nextDetail;
        _syncFormDefaults(updated, detail: nextDetail);
      });
      AppToast.success(
        'Estado actualizado a "${updated.state}" (rev ${updated.rev}).',
      );
      widget.onMutated?.call();
      unawaited(_loadAll(silent: true));
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isRevisionConflict) {
        AppToast.warning(
          'Conflicto de revisión detectado. Recargando Work Item...',
        );
        await _loadAll();
      } else if (e.isAuthError) {
        AppToast.error(e.message);
        await _promptAuthRenewal(e.message);
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _submitComment() async {
    final detail = _detail;
    if (detail == null) return;
    final texto = _comentarioCtrl.text.trim();
    if (texto.isEmpty) {
      AppToast.warning('Escribe un comentario antes de enviar.');
      return;
    }

    setState(() => _submitting = true);
    try {
      final htmlComment = await formatTrackedDevOpsCommentToHtml(
        texto,
        tracker: _commentMentionTracker,
        project: resolveAzureDevOpsProjectName(
          project: detail.summary.project,
          areaPath: detail.summary.areaPath,
          url: detail.summary.webUrl,
        ),
        mentionUsers: DevOpsUserMentionService.mentionsFromDetail(
          detail,
          participants: _history?.participants,
        ),
      );
      final added = await AzureDevOpsService.instance.agregarComentario(
        detail.summary.id,
        comentario: htmlComment,
        ticketDespliegueId: widget.ticketDespliegueId,
        notificarInvolucrados: _notificarComentario,
      );
      if (!mounted) return;
      _comentarioCtrl.clear();
      _commentMentionTracker.clear();
      setState(() {
        _detail = detail.copyWith(comments: [...detail.comments, added]);
      });
      AppToast.success('Comentario publicado en #${detail.summary.id}.');
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        AppToast.error(e.message);
        await _promptAuthRenewal(e.message);
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<bool> _confirmDeleteComment(
    AzureDevOpsComment comment, {
    required int workItemId,
    required bool isMine,
  }) async {
    final author = comment.createdBy ?? comment.createdByEmail ?? 'Usuario';
    final plain = normalizeDevOpsRichTextToMarkdown(
      comment.text,
    ).replaceAll(RegExp(r'\s+'), ' ').trim();
    final excerpt = plain.length > 120
        ? '${plain.substring(0, 117)}...'
        : plain;

    final confirmed = await showFloatingDialog<bool>(context, (ctx, close) {
      final cs = Theme.of(ctx).colorScheme;
      return AlertDialog(
        title: const Text('Eliminar comentario'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '¿Deseas eliminar este comentario del Work Item #$workItemId?',
              ),
              const SizedBox(height: 8),
              Text(
                isMine ? 'Autor: $author (Tú)' : 'Autor: $author',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurfaceVariant,
                ),
              ),
              if (!isMine) ...[
                const SizedBox(height: 4),
                Text(
                  'Este comentario pertenece a otro usuario. Azure DevOps solo permitirá eliminarlo si tienes permisos suficientes.',
                  style: TextStyle(fontSize: 11.5, color: cs.error),
                ),
              ],
              if (excerpt.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Text(
                    excerpt,
                    style: TextStyle(
                      fontSize: 12,
                      fontStyle: FontStyle.italic,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => close(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => close(true),
            child: const Text('Eliminar'),
          ),
        ],
      );
    });
    return confirmed == true;
  }

  Future<void> _deleteComment(
    AzureDevOpsComment comment, {
    required bool isMine,
  }) async {
    final detail = _detail;
    if (detail == null || comment.id <= 0 || _deletingCommentId != null) return;

    final confirmed = await _confirmDeleteComment(
      comment,
      workItemId: detail.summary.id,
      isMine: isMine,
    );
    if (!confirmed || !mounted) return;

    setState(() => _deletingCommentId = comment.id);
    try {
      await AzureDevOpsService.instance.eliminarComentario(
        detail.summary.id,
        comment.id,
        ticketDespliegueId: widget.ticketDespliegueId,
        notificarInvolucrados: _notificarComentario,
      );
      if (!mounted) return;
      final current = _detail;
      if (current != null) {
        setState(() {
          _detail = current.copyWith(
            comments: current.comments
                .where((item) => item.id != comment.id)
                .toList(),
          );
        });
      }
      AppToast.success('Comentario eliminado de #${detail.summary.id}.');
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        AppToast.error(e.message);
        await _promptAuthRenewal(e.message);
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _deletingCommentId = null);
    }
  }

  Future<void> _submitPatch() async {
    final detail = _detail;
    if (detail == null) return;
    final summary = detail.summary;

    final origAsignado = summary.assignedToEmail ?? summary.assignedTo ?? '';
    final newAsignado = _asignadoCtrl.text.trim();
    final asignadoChanged = !_clearAsignado && newAsignado != origAsignado;

    final origIter = summary.iterationPath ?? '';
    final newIter = _iterationCtrl.text.trim();
    final iterChanged = newIter.isNotEmpty && newIter != origIter;

    final origArea = summary.areaPath ?? '';
    final newArea = _areaCtrl.text.trim();
    final areaChanged = newArea.isNotEmpty && newArea != origArea;

    int? newPrioridad;
    if (_supportsPriority) {
      final prioText = _prioridadCtrl.text.trim();
      if (prioText.isNotEmpty) {
        final parsed = int.tryParse(prioText);
        if (parsed == null) {
          AppToast.warning('La prioridad debe ser un número entero.');
          return;
        }
        final allowed = _allowedPriorities;
        if (allowed.isNotEmpty && !allowed.contains(parsed)) {
          AppToast.warning(
            'La prioridad "$parsed" no es válida para este tipo de Work Item. Valores permitidos: ${allowed.join(', ')}.',
          );
          return;
        }
        if (parsed != summary.priority) {
          newPrioridad = parsed;
        }
      }
    }

    Map<String, dynamic> mergedExtra = {};
    final extraRaw = _camposAdicionalesCtrl.text.trim();
    if (extraRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(extraRaw);
        if (decoded is! Map) {
          AppToast.warning(
            'Campos adicionales debe ser un objeto JSON (ej. {"Custom.Ambiente": "QA"}).',
          );
          return;
        }
        mergedExtra.addAll(Map<String, dynamic>.from(decoded));
      } catch (e) {
        AppToast.warning('JSON inválido en campos adicionales: $e');
        return;
      }
    }

    // Campos de contenido editados explícitamente (convierte Markdown → HTML para campos HTML)
    if (_shouldShowDescriptionField &&
        _descripcionCtrl.text != _origDescripcion) {
      mergedExtra['System.Description'] = markdownToDevOpsHtml(
        _descripcionCtrl.text,
      );
    }

    final acField = _effectiveAcceptanceCriteriaField;
    if (_shouldShowAcceptanceCriteriaField &&
        _criteriosAceptacionCtrl.text != _origCriteriosAceptacion) {
      mergedExtra[acField.referenceName] = _origAcWasHtml
          ? markdownToDevOpsHtml(_criteriosAceptacionCtrl.text)
          : _criteriosAceptacionCtrl.text;
    }

    final sysInfoField = _systemInfoField;
    if (sysInfoField != null && _systemInfoCtrl.text != _origSystemInfo) {
      mergedExtra[sysInfoField.referenceName] = _origSystemInfoWasHtml
          ? markdownToDevOpsHtml(_systemInfoCtrl.text)
          : _systemInfoCtrl.text;
    }

    final reproField = _reproStepsField;
    if (reproField != null && _reproStepsCtrl.text != _origReproSteps) {
      mergedExtra[reproField.referenceName] = _origReproStepsWasHtml
          ? markdownToDevOpsHtml(_reproStepsCtrl.text)
          : _reproStepsCtrl.text;
    }

    final resField = _resolutionField;
    if (resField != null && _resolucionCtrl.text != _origResolucion) {
      final saveResAsHtml = shouldSaveDevOpsFieldAsHtml(
        fieldType: resField.type,
        originalWasHtml: _origResWasHtml,
        currentMarkdown: _resolucionCtrl.text,
        hasAllowedValues: resField.allowedValues.isNotEmpty,
      );
      mergedExtra[resField.referenceName] = saveResAsHtml
          ? markdownToDevOpsHtml(_resolucionCtrl.text)
          : _resolucionCtrl.text;
    }

    final certField = _certificationField;
    if (certField != null) {
      if (certField.isBoolean) {
        if (_certificacionBoolValue != _origCertificacionBool &&
            _certificacionBoolValue != null) {
          mergedExtra[certField.referenceName] = _certificacionBoolValue;
        }
      } else if (_certificacionCtrl.text != _origCertificacion) {
        final saveCertAsHtml = shouldSaveDevOpsFieldAsHtml(
          fieldType: certField.type,
          originalWasHtml: _origCertWasHtml,
          currentMarkdown: _certificacionCtrl.text,
          hasAllowedValues: certField.allowedValues.isNotEmpty,
        );
        mergedExtra[certField.referenceName] = saveCertAsHtml
            ? markdownToDevOpsHtml(_certificacionCtrl.text)
            : _certificacionCtrl.text;
      }
    }

    final Map<String, dynamic>? extraJson = mergedExtra.isNotEmpty
        ? mergedExtra
        : null;

    final addTags = _agregarTagsCtrl.text.trim();
    final removeTags = _quitarTagsCtrl.text.trim();
    final patchComment = _patchComentarioCtrl.text.trim();

    if (!_clearAsignado &&
        !asignadoChanged &&
        addTags.isEmpty &&
        removeTags.isEmpty &&
        !iterChanged &&
        !areaChanged &&
        newPrioridad == null &&
        extraJson == null) {
      AppToast.warning('No hay cambios pendientes por aplicar.');
      return;
    }

    setState(() => _submitting = true);
    try {
      final htmlPatchComment = patchComment.isEmpty
          ? null
          : await formatTrackedDevOpsCommentToHtml(
              patchComment,
              tracker: _patchCommentMentionTracker,
              project: resolveAzureDevOpsProjectName(
                project: summary.project,
                areaPath: summary.areaPath,
                url: summary.webUrl,
              ),
              mentionUsers: DevOpsUserMentionService.mentionsFromDetail(
                detail,
                participants: _history?.participants,
              ),
            );
      final updated = await AzureDevOpsService.instance.actualizarWorkItem(
        summary.id,
        ticketDespliegueId: widget.ticketDespliegueId,
        asignadoA: asignadoChanged ? newAsignado : null,
        clearAsignadoA: _clearAsignado,
        agregarTags: addTags.isNotEmpty ? addTags : null,
        quitarTags: removeTags.isNotEmpty ? removeTags : null,
        iterationPath: iterChanged ? newIter : null,
        areaPath: areaChanged ? newArea : null,
        prioridad: newPrioridad,
        camposAdicionalesJson: extraJson,
        comentario: htmlPatchComment,
        expectedRev: summary.rev,
        notificarInvolucrados: _notificarPatch,
      );
      if (!mounted) return;
      _agregarTagsCtrl.clear();
      _quitarTagsCtrl.clear();
      _camposAdicionalesCtrl.clear();
      _patchComentarioCtrl.clear();
      _patchCommentMentionTracker.clear();
      setState(() {
        if (_maximizedDetailEditor != null &&
            _maximizedDetailEditor != 'estado') {
          _maximizedDetailEditor = null;
        }
        _detail = detail.copyWith(summary: updated);
        _syncFormDefaults(updated);
      });
      AppToast.success(
        'Work Item #${updated.id} actualizado (rev ${updated.rev}).',
      );
      widget.onMutated?.call();
      unawaited(_loadAll(silent: true));
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isRevisionConflict) {
        AppToast.warning(
          'Conflicto de revisión detectado. Recargando Work Item...',
        );
        await _loadAll();
      } else if (e.isAuthError) {
        AppToast.error(e.message);
        await _promptAuthRenewal(e.message);
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _pickAndUploadAttachments() async {
    final detail = _detail;
    if (detail == null) return;

    final result = await FilePicker.pickFiles(
      allowMultiple: true,
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;

    setState(() => _uploadingAttachment = true);
    var uploadedCount = 0;
    var currentRev = detail.summary.rev;
    final comment = _attachCommentMentionTracker.applyToOutgoingText(
      _adjuntoComentarioCtrl.text.trim(),
    );

    try {
      for (final file in result.files) {
        Uint8List? bytes = file.bytes;
        if (bytes == null && file.path != null && file.path!.isNotEmpty) {
          bytes = await File(file.path!).readAsBytes();
        }
        if (bytes == null || bytes.isEmpty) {
          AppToast.warning('Se omitió "${file.name}" porque está vacío.');
          continue;
        }

        await AzureDevOpsService.instance.uploadAttachment(
          detail.summary.id,
          fileName: file.name,
          bytes: bytes,
          comentario: comment.isNotEmpty ? comment : null,
          expectedRev: currentRev,
          notificarInvolucrados: _notificarAdjunto,
          project: detail.summary.project,
        );
        uploadedCount++;
        currentRev++;
      }

      if (!mounted) return;
      if (uploadedCount > 0) {
        _adjuntoComentarioCtrl.clear();
        _attachCommentMentionTracker.clear();
        if (_attachmentCommentMaximized) {
          setState(() => _attachmentCommentMaximized = false);
        }
        AppToast.success(
          uploadedCount == 1
              ? 'Archivo adjuntado a #${detail.summary.id}.'
              : '$uploadedCount archivos adjuntados a #${detail.summary.id}.',
        );
        widget.onMutated?.call();
        await _loadAll(silent: true);
      }
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isRevisionConflict) {
        AppToast.warning(
          'Conflicto de revisión detectado. Recargando Work Item...',
        );
        await _loadAll();
      } else if (e.isAuthError) {
        AppToast.error(e.message);
        await _promptAuthRenewal(e.message);
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _uploadingAttachment = false);
    }
  }

  Future<void> _downloadAttachment(AzureDevOpsAttachmentSummary att) async {
    if (att.id.isEmpty) {
      AppToast.warning('No se pudo determinar el ID del adjunto.');
      return;
    }
    setState(() => _busyAttachmentId = att.id);
    try {
      final bytes = await AzureDevOpsService.instance.downloadAttachment(
        att.id,
        project: _detail?.summary.project,
        fileName: att.fileName,
      );
      if (!mounted) return;
      final savePath = await FilePicker.saveFile(
        dialogTitle: 'Guardar adjunto',
        fileName: att.fileName,
      );
      if (savePath == null || savePath.trim().isEmpty) return;
      await File(savePath).writeAsBytes(bytes);
      if (!mounted) return;
      AppToast.success('Adjunto guardado en $savePath');
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        AppToast.error(e.message);
        await _promptAuthRenewal(e.message);
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busyAttachmentId = null);
    }
  }

  Future<void> _deleteAttachment(AzureDevOpsAttachmentSummary att) async {
    final detail = _detail;
    if (detail == null || att.id.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar adjunto'),
        content: Text(
          '¿Deseas eliminar "${att.fileName}" del Work Item #${detail.summary.id}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busyAttachmentId = att.id);
    try {
      await AzureDevOpsService.instance.deleteAttachment(
        detail.summary.id,
        att.id,
        expectedRev: detail.summary.rev,
        notificarInvolucrados: _notificarAdjunto,
      );
      if (!mounted) return;
      AppToast.success('Adjunto "${att.fileName}" eliminado.');
      widget.onMutated?.call();
      await _loadAll(silent: true);
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isRevisionConflict) {
        AppToast.warning(
          'Conflicto de revisión detectado. Recargando Work Item...',
        );
        await _loadAll();
      } else if (e.isAuthError) {
        AppToast.error(e.message);
        await _promptAuthRenewal(e.message);
      } else {
        AppToast.error(e.message);
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busyAttachmentId = null);
    }
  }

  /// Sube una imagen pegada (`Ctrl+V`), arrastrada (drag & drop) o elegida
  /// desde el editor Markdown usando `POST /tools/azure-devops/adjuntos/subir`
  /// (sin vincularla a Attachments ni modificar el Work Item) y devuelve su URL
  /// para insertarla como `![archivo](url)`.
  Future<String?> _uploadInlineImage(String fileName, Uint8List bytes) async {
    final detail = _detail;
    if (detail == null || bytes.isEmpty) return null;

    try {
      final uploaded = await AzureDevOpsService.instance.uploadInlineAttachment(
        fileName: fileName,
        bytes: bytes,
        project: detail.summary.project,
        workItemId: detail.summary.id,
      );
      if (!mounted) return uploaded.url;
      if (uploaded.url.trim().isEmpty) {
        AppToast.warning(
          'La imagen "$fileName" se subió pero Azure DevOps no devolvió su URL.',
        );
        return null;
      }
      AppToast.success('Imagen "$fileName" subida e insertada.');
      return uploaded.url;
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return null;
      if (e.isAuthError) {
        AppToast.error(e.message);
        await _promptAuthRenewal(e.message);
      } else {
        AppToast.error(e.message);
      }
      return null;
    } catch (e) {
      if (mounted) {
        AppToast.error(
          'No se pudo subir la imagen: ${e.toString().replaceFirst('Exception: ', '')}',
        );
      }
      return null;
    }
  }

  String _formatDateLabel(String? rawIso) {
    if (rawIso == null || rawIso.trim().isEmpty) return '';
    final dt = DateTime.tryParse(rawIso.trim())?.toLocal();
    if (dt == null) return rawIso.trim();
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inSeconds < 60 && !diff.isNegative) return 'ahora';
    if (diff.inMinutes < 60 && !diff.isNegative) {
      return 'hace ${diff.inMinutes}m';
    }
    if (diff.inHours < 24 && !diff.isNegative) {
      return 'hace ${diff.inHours}h';
    }
    if (diff.inDays < 7 && !diff.isNegative) {
      return 'hace ${diff.inDays}d';
    }
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    return '$dd/$mm/${dt.year} $hh:$min';
  }

  String _formatFullDate(String? rawIso) {
    if (rawIso == null || rawIso.trim().isEmpty) return '';
    final dt = DateTime.tryParse(rawIso.trim())?.toLocal();
    if (dt == null) return rawIso.trim();
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    return '$dd/$mm/${dt.year} $hh:$min';
  }

  InputDecoration _styledInputDecoration(
    BuildContext context, {
    String? labelText,
    String? hintText,
    String? helperText,
    Widget? prefixIcon,
    Widget? suffixIcon,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    return InputDecoration(
      labelText: labelText,
      hintText: hintText,
      helperText: helperText,
      helperMaxLines: 2,
      helperStyle: TextStyle(
        fontSize: 10.8,
        color: cs.onSurfaceVariant.withValues(alpha: 0.85),
      ),
      hintStyle: TextStyle(
        fontSize: 12,
        color: isDark
            ? Colors.white.withValues(alpha: 0.48)
            : cs.onSurfaceVariant.withValues(alpha: 0.65),
      ),
      prefixIcon: prefixIcon,
      suffixIcon: suffixIcon,
      isDense: true,
      filled: true,
      fillColor: isDark
          ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
          : cs.surfaceContainerLowest,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: cs.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(
          color: cs.outlineVariant.withValues(alpha: isDark ? 0.42 : 0.65),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: cs.primary, width: 1.6),
      ),
    );
  }

  Widget _buildPanelLoadingSkeleton(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final barColor = isDark
        ? cs.surfaceContainerHighest.withValues(alpha: 0.45)
        : cs.surfaceContainerHigh.withValues(alpha: 0.85);

    Widget bone({double? width, required double height, double radius = 6}) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: barColor,
          borderRadius: BorderRadius.circular(radius),
        ),
      );
    }

    return Padding(
      key: const ValueKey('wi_panel_loading_skeleton'),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              bone(width: 68, height: 22, radius: 6),
              const SizedBox(width: 8),
              bone(width: 96, height: 22, radius: 6),
              const Spacer(),
              bone(width: 28, height: 28, radius: 8),
            ],
          ),
          const SizedBox(height: 12),
          FractionallySizedBox(widthFactor: 0.85, child: bone(height: 18)),
          const SizedBox(height: 8),
          FractionallySizedBox(widthFactor: 0.55, child: bone(height: 13)),
          const SizedBox(height: 18),
          Row(
            children: [
              bone(width: 84, height: 28, radius: 8),
              const SizedBox(width: 8),
              bone(width: 96, height: 28, radius: 8),
              const SizedBox(width: 8),
              bone(width: 84, height: 28, radius: 8),
            ],
          ),
          const SizedBox(height: 18),
          Expanded(
            child: ListView.separated(
              physics: const NeverScrollableScrollPhysics(),
              itemCount: 4,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (_, _) => Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isDark
                      ? cs.surfaceContainerLow
                      : cs.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    bone(width: 110, height: 11, radius: 4),
                    const SizedBox(height: 8),
                    FractionallySizedBox(
                      widthFactor: 0.9,
                      child: bone(height: 14, radius: 4),
                    ),
                    const SizedBox(height: 6),
                    FractionallySizedBox(
                      widthFactor: 0.65,
                      child: bone(height: 12, radius: 4),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    if (_loading) {
      return _buildPanelLoadingSkeleton(context);
    }

    if (_error != null && _detail == null) {
      final isNotFound =
          _error!.toLowerCase().contains('404') ||
          _error!.toLowerCase().contains('tf401232') ||
          _error!.toLowerCase().contains('does not exist');
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isNotFound ? Icons.link_off_rounded : Icons.cloud_off_rounded,
                size: 36,
                color: isNotFound ? Colors.orange : cs.error,
              ),
              const SizedBox(height: 10),
              Text(
                isNotFound
                    ? 'Work Item #${widget.workItemId} no existe en Azure DevOps'
                    : 'No se pudo cargar el Work Item #${widget.workItemId}',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                isNotFound
                    ? 'El número #${widget.workItemId} no corresponde a un Work Item válido en humanoseguros/SirWeb (o no tienes acceso a ese proyecto). Edita la ficha local y coloca el número o URL real de Azure DevOps.'
                    : _error!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  color: isNotFound ? cs.onSurfaceVariant : cs.error,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (widget.onOpenLocalTicket != null)
                    FilledButton.icon(
                      onPressed: widget.onOpenLocalTicket,
                      icon: const Icon(Icons.edit_outlined, size: 16),
                      label: const Text('Editar ficha local'),
                    ),
                  OutlinedButton.icon(
                    onPressed: _loadAll,
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Reintentar'),
                  ),
                  if (!isNotFound &&
                      (AzureDevOpsAuthService.instance.needsRenewal.value ||
                          !AzureDevOpsAuthService
                              .instance
                              .hasCredentials
                              .value))
                    FilledButton.icon(
                      onPressed: () => _promptAuthRenewal(_error!),
                      icon: const Icon(Icons.vpn_key_rounded, size: 16),
                      label: const Text('Configurar credencial'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final detail = _detail!;
    final s = detail.summary;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final typeVisual = _workItemTypeVisual(s.workItemType);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Cabecera del Work Item
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: isDark
                  ? [cs.surfaceContainerHigh, cs.surfaceContainer]
                  : [cs.surfaceContainerLow, cs.surface],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            border: Border(
              bottom: BorderSide(
                color: cs.outlineVariant.withValues(
                  alpha: isDark ? 0.35 : 0.55,
                ),
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: typeVisual.color.withValues(
                          alpha: isDark ? 0.22 : 0.12,
                        ),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: typeVisual.color.withValues(alpha: 0.4),
                          width: 0.8,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            typeVisual.icon,
                            size: 12.5,
                            color: typeVisual.color,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              '${s.workItemType} #${s.id}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: typeVisual.color,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _StateChip(state: s.state),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest.withValues(
                        alpha: isDark ? 0.45 : 0.7,
                      ),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      'rev ${s.rev}',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: cs.onSurfaceVariant,
                        fontFamily: 'Consolas',
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (_detail != null)
                    IconButton(
                      tooltip: 'Analizar Work Item con GitHub Copilot',
                      iconSize: 17,
                      visualDensity: VisualDensity.compact,
                      color: cs.primary,
                      onPressed: () {
                        WorkItemCopilotDialog.show(
                          context,
                          detail: _detail!,
                          pipelines: _pipelines,
                          ticketDespliegueId: widget.ticketDespliegueId,
                        );
                      },
                      icon: const Icon(Icons.auto_awesome_rounded),
                    ),
                  if (!widget.isExpandedWindow)
                    IconButton(
                      tooltip: 'Abrir en ventana ampliada',
                      iconSize: 17,
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        if (widget.onExpandToModal != null) {
                          widget.onExpandToModal!(_tabController.index);
                          return;
                        }
                        showAzureDevOpsWorkItemWindow(
                          context,
                          workItemId: widget.workItemId,
                          title: s.title,
                          ticketDespliegueId: widget.ticketDespliegueId,
                          knownStates: widget.knownStates,
                          initialTabIndex: _tabController.index,
                          onMutated: () {
                            _loadAll();
                            widget.onMutated?.call();
                          },
                          onOpenLocalTicket: widget.onOpenLocalTicket,
                        );
                      },
                      icon: const Icon(Icons.open_in_full_rounded),
                    ),
                  if (widget.onOpenLocalTicket != null)
                    IconButton(
                      tooltip: 'Abrir ficha local',
                      iconSize: 17,
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onOpenLocalTicket,
                      icon: const Icon(Icons.description_outlined),
                    ),
                  if (s.webUrl != null && s.webUrl!.isNotEmpty)
                    IconButton(
                      tooltip: 'Abrir en Azure DevOps',
                      iconSize: 17,
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _openExternalUrl(s.webUrl),
                      icon: const Icon(Icons.open_in_new_rounded),
                    ),
                  IconButton(
                    tooltip: 'Refrescar Work Item',
                    iconSize: 17,
                    visualDensity: VisualDensity.compact,
                    onPressed: _submitting ? null : () => _loadAll(),
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SelectableText(
                s.title,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                  color: cs.onSurface,
                ),
              ),
              if (s.tags.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: s.tags
                      .map(
                        (tag) => Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: cs.secondaryContainer.withValues(
                              alpha: isDark ? 0.55 : 0.75,
                            ),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: cs.outlineVariant.withValues(alpha: 0.35),
                              width: 0.7,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.label_outline_rounded,
                                size: 11,
                                color: cs.onSecondaryContainer.withValues(
                                  alpha: 0.8,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                tag,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: cs.onSecondaryContainer,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                      .toList(),
                ),
              ],
            ],
          ),
        ),

        // Sub-pestañas
        Container(
          decoration: BoxDecoration(
            color: cs.surface,
            border: Border(
              bottom: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
          ),
          child: TabBar(
            controller: _tabController,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            dividerColor: Colors.transparent,
            indicatorWeight: 2.5,
            labelPadding: const EdgeInsets.symmetric(horizontal: 12),
            labelStyle: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
            unselectedLabelStyle: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
            ),
            tabs: [
              const Tab(
                height: 36,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.article_outlined, size: 14),
                    SizedBox(width: 5),
                    Text('Detalle'),
                  ],
                ),
              ),
              Tab(
                height: 36,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.forum_outlined, size: 14),
                    const SizedBox(width: 5),
                    Text('Comentarios (${detail.comments.length})'),
                  ],
                ),
              ),
              Tab(
                height: 36,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.attach_file_rounded, size: 14),
                    const SizedBox(width: 4),
                    Text('Adjuntos (${detail.attachments.length})'),
                  ],
                ),
              ),
              Tab(
                height: 36,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.rocket_launch_outlined, size: 14),
                    const SizedBox(width: 5),
                    Text(
                      'Pipelines (${(_pipelines?.builds.length ?? 0) + (_pipelines?.releases.length ?? 0)})',
                    ),
                  ],
                ),
              ),
              Tab(
                key: const ValueKey('wi_panel_history_tab'),
                height: 36,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.history_rounded, size: 14),
                    const SizedBox(width: 5),
                    Text('Historial (${_history?.entries.length ?? 0})'),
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
              RepaintBoundary(child: _buildDetailTab(detail)),
              RepaintBoundary(child: _buildCommentsTab(detail)),
              RepaintBoundary(child: _buildAttachmentsTab(detail)),
              RepaintBoundary(child: _buildRelationsAndPipelinesTab(detail)),
              RepaintBoundary(child: _buildHistoryTab(detail)),
            ],
          ),
        ),
      ],
    );
  }

  Color? _parseHexColor(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final clean = raw.trim().replaceFirst('#', '');
    if (clean.length == 6) {
      final value = int.tryParse('FF$clean', radix: 16);
      if (value != null) return Color(value);
    } else if (clean.length == 8) {
      final value = int.tryParse(clean, radix: 16);
      if (value != null) return Color(value);
    }
    return null;
  }

  static const Set<String> _hiddenExtraFieldKeys = {
    'system.id',
    'system.rev',
    'system.title',
    'system.state',
    'system.workitemtype',
    'system.assignedto',
    'system.tags',
    'system.iterationpath',
    'system.areapath',
    'system.description',
    'system.reason',
    'system.changeddate',
    'system.createddate',
    'system.createdby',
    'system.changedby',
    'system.teamproject',
    'system.history',
    'microsoft.vsts.common.priority',
    'microsoft.vsts.common.statechangedate',
    'system.watermark',
    'system.commentcount',
    'system.boardcolumn',
    'system.boardcolumndone',
  };

  String _labelForExtraField(String referenceName) {
    final meta = _metadata;
    if (meta != null) {
      final lower = referenceName.toLowerCase();
      for (final f in meta.fields) {
        if (f.referenceName.toLowerCase() == lower && f.name.isNotEmpty) {
          return f.name;
        }
      }
    }
    final lastPart = referenceName.contains('.')
        ? referenceName.split('.').last
        : referenceName;
    return lastPart
        .replaceAllMapped(
          RegExp(r'([a-z])([A-Z])'),
          (m) => '${m.group(1)} ${m.group(2)}',
        )
        .replaceAll('_', ' ')
        .trim();
  }

  List<MapEntry<String, dynamic>> _otherExtraFields(
    AzureDevOpsWorkItemDetail detail,
  ) {
    final handled = <String>{
      ..._hiddenExtraFieldKeys,
      if (_acceptanceCriteriaField != null)
        _acceptanceCriteriaField!.referenceName.toLowerCase(),
      if (_systemInfoField != null)
        _systemInfoField!.referenceName.toLowerCase(),
      if (_reproStepsField != null)
        _reproStepsField!.referenceName.toLowerCase(),
      if (_resolutionField != null)
        _resolutionField!.referenceName.toLowerCase(),
      if (_certificationField != null)
        _certificationField!.referenceName.toLowerCase(),
    };

    final entries = <MapEntry<String, dynamic>>[];
    for (final entry in detail.extraFields.entries) {
      final keyLower = entry.key.toLowerCase();
      if (handled.contains(keyLower)) continue;
      if (keyLower.startsWith('wef_')) continue;
      final val = entry.value;
      if (val == null) continue;
      if (val is String && val.trim().isEmpty) continue;
      entries.add(entry);
    }
    entries.sort(
      (a, b) => _labelForExtraField(
        a.key,
      ).toLowerCase().compareTo(_labelForExtraField(b.key).toLowerCase()),
    );
    return entries;
  }

  /// Campos adicionales definidos por la metadata del tipo de Work Item que
  /// actualmente están vacíos (no se muestran en los editores dedicados ni en
  /// `_otherExtraFields`), útiles para inspeccionar y precargar en el JSON.
  List<AzureDevOpsWorkItemFieldDefinition> _emptyMetadataFields(
    AzureDevOpsWorkItemDetail detail,
  ) {
    final meta = _metadata;
    if (meta == null || meta.fields.isEmpty) return const [];
    final handled = <String>{
      ..._hiddenExtraFieldKeys,
      if (_acceptanceCriteriaField != null)
        _acceptanceCriteriaField!.referenceName.toLowerCase(),
      if (_systemInfoField != null)
        _systemInfoField!.referenceName.toLowerCase(),
      if (_reproStepsField != null)
        _reproStepsField!.referenceName.toLowerCase(),
      if (_resolutionField != null)
        _resolutionField!.referenceName.toLowerCase(),
      if (_certificationField != null)
        _certificationField!.referenceName.toLowerCase(),
      ..._otherExtraFields(detail).map((e) => e.key.toLowerCase()),
    };
    final result = <AzureDevOpsWorkItemFieldDefinition>[];
    for (final f in meta.fields) {
      final refLower = f.referenceName.toLowerCase();
      if (handled.contains(refLower)) continue;
      if (refLower.startsWith('wef_') ||
          refLower.startsWith('system.node') ||
          refLower.startsWith('system.authorized') ||
          refLower.startsWith('system.areaid') ||
          refLower.startsWith('system.iterationid') ||
          refLower.startsWith('system.personid') ||
          refLower.startsWith('system.parent')) {
        continue;
      }
      result.add(f);
    }
    result.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return result;
  }

  void _prefillFieldInExtraJson(AzureDevOpsWorkItemFieldDefinition field) {
    Map<String, dynamic> current = {};
    final raw = _camposAdicionalesCtrl.text.trim();
    if (raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          current = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        // Si el JSON actual está incompleto, se reemplaza por un objeto limpio.
      }
    }
    if (!current.containsKey(field.referenceName)) {
      current[field.referenceName] = field.allowedValues.isNotEmpty
          ? field.allowedValues.first
          : (field.isBoolean ? false : '');
    }
    _camposAdicionalesCtrl.text = const JsonEncoder.withIndent(
      '  ',
    ).convert(current);
    setState(() {});
  }

  Color _stateAccentColor(String state, ColorScheme cs) {
    final lower = state.toLowerCase();
    if (lower.contains('hecho') ||
        lower.contains('cerrad') ||
        lower.contains('complet') ||
        lower.contains('certificad') ||
        lower.contains('done') ||
        lower.contains('closed')) {
      return Colors.green;
    }
    if (lower.contains('curso') ||
        lower.contains('progreso') ||
        lower.contains('activo') ||
        lower.contains('active') ||
        lower.contains('doing')) {
      return const Color(0xFF0078D4);
    }
    if (lower.contains('bloque') ||
        lower.contains('rechaz') ||
        lower.contains('removed')) {
      return Colors.redAccent;
    }
    return Colors.amber.shade700;
  }

  /// Selector profesional de estado basado en `MenuAnchor` + `InputDecorator`,
  /// seguro dentro de ventanas flotantes y overlays (sin `DropdownButton`).
  Widget _buildStateDropdown(
    BuildContext context, {
    required String currentState,
    required List<AzureDevOpsWorkItemStateOption> suggestedStates,
    required String labelText,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final selectedText = _estadoCtrl.text.trim();
    final selectedOption = suggestedStates.firstWhere(
      (st) => st.name.trim().toLowerCase() == selectedText.toLowerCase(),
      orElse: () => AzureDevOpsWorkItemStateOption(name: selectedText),
    );
    final selectedColor =
        _parseHexColor(selectedOption.color) ??
        _stateAccentColor(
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
      menuChildren: suggestedStates.map((st) {
        final isSelected =
            selectedText.toLowerCase() == st.name.trim().toLowerCase();
        final isCurrent =
            currentState.trim().toLowerCase() == st.name.trim().toLowerCase();
        final dotColor =
            _parseHexColor(st.color) ?? _stateAccentColor(st.name, cs);
        return MenuItemButton(
          onPressed: () => unawaited(_onStateSelected(st.name)),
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
          borderRadius: BorderRadius.circular(9),
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: InputDecorator(
            decoration: _styledInputDecoration(
              context,
              labelText: labelText,
              suffixIcon: Icon(
                controller.isOpen
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: cs.onSurfaceVariant,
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
                    selectedText.isEmpty
                        ? 'Seleccionar estado...'
                        : selectedText,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: selectedText.isEmpty
                          ? cs.onSurfaceVariant
                          : cs.onSurface,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildDetailTab(AzureDevOpsWorkItemDetail detail) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final s = detail.summary;
    final metadataStates = _metadata?.states ?? const [];
    final List<AzureDevOpsWorkItemStateOption> suggestedStates;
    if (metadataStates.isNotEmpty) {
      final hasCurrent =
          s.state.trim().isEmpty ||
          metadataStates.any(
            (st) =>
                st.name.trim().toLowerCase() == s.state.trim().toLowerCase(),
          );
      suggestedStates = hasCurrent
          ? metadataStates
          : [
              ...metadataStates,
              AzureDevOpsWorkItemStateOption(name: s.state.trim()),
            ];
    } else {
      suggestedStates = <String>{
        if (s.state.isNotEmpty) s.state,
        ...widget.knownStates.where((e) => e.trim().isNotEmpty),
      }.map((name) => AzureDevOpsWorkItemStateOption(name: name)).toList();
    }

    final acField = _effectiveAcceptanceCriteriaField;
    final showDescription = _shouldShowDescriptionField;
    final showAc = _shouldShowAcceptanceCriteriaField;
    final sysInfoField = _systemInfoField;
    final reproField = _reproStepsField;
    final resField = _resolutionField;
    final certField = _certificationField;
    final otherFields = _otherExtraFields(detail);
    final emptyMetaFields = _emptyMetadataFields(detail);
    final hasPending = _hasPendingFieldChanges;
    final allCollapsed = _kDetailSectionIds.every(
      (id) => _collapsedSections.contains(id),
    );

    final stateActionRow = Row(
      children: [
        Checkbox(
          value: _notificarEstado,
          visualDensity: VisualDensity.compact,
          onChanged: (v) => setState(() => _notificarEstado = v ?? true),
        ),
        const Expanded(
          child: Text('Notificar involucrados', style: TextStyle(fontSize: 12)),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          onPressed: _submitting ? null : _submitStateChange,
          icon: _submitting
              ? const SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.check_rounded, size: 15),
          label: const Text('Aplicar estado'),
        ),
      ],
    );

    final patchActionRow = Row(
      children: [
        Checkbox(
          value: _notificarPatch,
          visualDensity: VisualDensity.compact,
          onChanged: (v) => setState(() => _notificarPatch = v ?? true),
        ),
        Expanded(
          child: Text(
            hasPending
                ? 'Cambios pendientes · Notificar (rev ${s.rev})'
                : 'Notificar involucrados (rev ${s.rev})',
            style: TextStyle(
              fontSize: 11.8,
              fontWeight: hasPending ? FontWeight.w600 : FontWeight.normal,
              color: hasPending ? cs.primary : cs.onSurfaceVariant,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (hasPending) ...[
          TextButton(
            onPressed: _submitting ? null : _discardFieldChanges,
            child: const Text('Descartar'),
          ),
          const SizedBox(width: 6),
        ],
        FilledButton.icon(
          style: FilledButton.styleFrom(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          onPressed: _submitting ? null : _submitPatch,
          icon: const Icon(Icons.save_outlined, size: 15),
          label: const Text('Guardar cambios'),
        ),
      ],
    );

    final activeMaximizedDetail =
        _maximizedDetailEditor == 'auditoria' && !hasPending
        ? null
        : _maximizedDetailEditor;

    Widget wrapMaximizedEditor(Widget editor) {
      return Column(
        children: [
          Expanded(
            child: Container(
              color: isDark ? const Color(0xFF17181E) : cs.surfaceContainerLow,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: editor,
            ),
          ),
        ],
      );
    }

    Widget buildAllowedValueChipsFooter(
      AzureDevOpsWorkItemFieldDefinition field,
      TextEditingController controller,
    ) {
      if (field.allowedValues.isEmpty) return patchActionRow;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: field.allowedValues.map((val) {
              final selected =
                  controller.text.trim().toLowerCase() == val.toLowerCase();
              return ChoiceChip(
                label: Text(val, style: const TextStyle(fontSize: 11)),
                selected: selected,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => setState(() => controller.text = val),
              );
            }).toList(),
          ),
          const SizedBox(height: 8),
          patchActionRow,
        ],
      );
    }

    if (activeMaximizedDetail == 'estado') {
      return wrapMaximizedEditor(
        DevOpsMarkdownEditor(
          key: ValueKey('wi-state-comment-${s.id}'),
          title: 'Comentario del cambio de estado (opcional)',
          referenceName: 'System.History',
          helperText:
              'Se registra en Discussion / Comentarios (System.History) junto al cambio de estado.',
          icon: Icons.chat_bubble_outline_rounded,
          controller: _estadoComentarioCtrl,
          hintText:
              'Escribe el contexto del cambio de estado en Markdown (@ para mencionar, Ctrl+V o arrastra imágenes)...',
          emptyPreviewText: 'Sin comentario para este cambio de estado.',
          startInPreviewWhenNotEmpty: false,
          minLines: 3,
          maxLines: 8,
          fillAvailableHeight: true,
          showExpandToggle: true,
          isExpanded: true,
          onToggleExpand: () => setState(() => _maximizedDetailEditor = null),
          onUploadImage: _uploadInlineImage,
          onSearchMentions: _searchMentions,
          suggestedMentions: _localMentionSuggestions,
          mentionTracker: _stateCommentMentionTracker,
          onChanged: () => setState(() {}),
          footer: stateActionRow,
        ),
      );
    }

    if (activeMaximizedDetail == 'auditoria') {
      return wrapMaximizedEditor(
        DevOpsMarkdownEditor(
          key: ValueKey('wi-patch-comment-${s.id}'),
          title: 'Comentario de auditoría (opcional)',
          referenceName: 'System.History',
          helperText:
              'Se registra en Discussion / Comentarios al guardar los campos modificados.',
          icon: Icons.history_edu_outlined,
          controller: _patchComentarioCtrl,
          hintText:
              'Motivo de la actualización en Markdown (@ para mencionar, Ctrl+V o arrastra imágenes)...',
          emptyPreviewText: 'Sin comentario de auditoría.',
          startInPreviewWhenNotEmpty: false,
          minLines: 2,
          maxLines: 5,
          fillAvailableHeight: true,
          showExpandToggle: true,
          isExpanded: true,
          onToggleExpand: () => setState(() => _maximizedDetailEditor = null),
          onUploadImage: _uploadInlineImage,
          onSearchMentions: _searchMentions,
          suggestedMentions: _localMentionSuggestions,
          mentionTracker: _patchCommentMentionTracker,
          onChanged: () => setState(() {}),
          footer: patchActionRow,
        ),
      );
    }

    if (activeMaximizedDetail == 'descripcion') {
      return wrapMaximizedEditor(
        DevOpsMarkdownEditor(
          key: ValueKey('wi-desc-${s.id}'),
          title: 'Descripción',
          referenceName: 'System.Description',
          icon: Icons.notes_rounded,
          controller: _descripcionCtrl,
          hintText:
              'Escribe la descripción en Markdown (soporta encabezados, listas, código, enlaces e imágenes)...',
          isModified: _descripcionCtrl.text != _origDescripcion,
          fillAvailableHeight: true,
          showExpandToggle: true,
          isExpanded: true,
          onToggleExpand: () => setState(() => _maximizedDetailEditor = null),
          onUploadImage: _uploadInlineImage,
          onChanged: () => setState(() {}),
          footer: patchActionRow,
        ),
      );
    }

    if (activeMaximizedDetail == 'criterios' && showAc) {
      return wrapMaximizedEditor(
        DevOpsMarkdownEditor(
          key: ValueKey('wi-ac-${s.id}-${acField.referenceName}'),
          title: acField.name.isNotEmpty
              ? acField.name
              : 'Criterios de Aceptación',
          referenceName: acField.referenceName,
          icon: Icons.fact_check_outlined,
          controller: _criteriosAceptacionCtrl,
          hintText: 'Escribe los criterios de aceptación en Markdown...',
          isModified: _criteriosAceptacionCtrl.text != _origCriteriosAceptacion,
          fillAvailableHeight: true,
          showExpandToggle: true,
          isExpanded: true,
          onToggleExpand: () => setState(() => _maximizedDetailEditor = null),
          onUploadImage: _uploadInlineImage,
          onChanged: () => setState(() {}),
          footer: patchActionRow,
        ),
      );
    }

    if (activeMaximizedDetail == 'systemInfo' && sysInfoField != null) {
      return wrapMaximizedEditor(
        DevOpsMarkdownEditor(
          key: ValueKey('wi-sysinfo-${s.id}-${sysInfoField.referenceName}'),
          title: sysInfoField.name.isNotEmpty
              ? sysInfoField.name
              : 'System Info',
          referenceName: sysInfoField.referenceName,
          icon: Icons.memory_rounded,
          controller: _systemInfoCtrl,
          hintText:
              'Información técnica del sistema / detalle de cierre técnico en Markdown...',
          isModified: _systemInfoCtrl.text != _origSystemInfo,
          fillAvailableHeight: true,
          showExpandToggle: true,
          isExpanded: true,
          onToggleExpand: () => setState(() => _maximizedDetailEditor = null),
          onUploadImage: _uploadInlineImage,
          onChanged: () => setState(() {}),
          footer: patchActionRow,
        ),
      );
    }

    if (activeMaximizedDetail == 'reproSteps' && reproField != null) {
      return wrapMaximizedEditor(
        DevOpsMarkdownEditor(
          key: ValueKey('wi-repro-${s.id}-${reproField.referenceName}'),
          title: reproField.name.isNotEmpty
              ? reproField.name
              : 'Pasos para reproducir',
          referenceName: reproField.referenceName,
          icon: Icons.bug_report_outlined,
          controller: _reproStepsCtrl,
          hintText: 'Describe los pasos para reproducir en Markdown...',
          isModified: _reproStepsCtrl.text != _origReproSteps,
          fillAvailableHeight: true,
          showExpandToggle: true,
          isExpanded: true,
          onToggleExpand: () => setState(() => _maximizedDetailEditor = null),
          onUploadImage: _uploadInlineImage,
          onChanged: () => setState(() {}),
          footer: patchActionRow,
        ),
      );
    }

    if (activeMaximizedDetail == 'resolucion' && resField != null) {
      return wrapMaximizedEditor(
        DevOpsMarkdownEditor(
          key: ValueKey('wi-dyn-${s.id}-${resField.referenceName}'),
          title: resField.name,
          referenceName: resField.referenceName,
          icon: Icons.build_circle_outlined,
          controller: _resolucionCtrl,
          hintText: 'Escribe ${resField.name.toLowerCase()} en Markdown...',
          isModified: _resolucionCtrl.text != _origResolucion,
          fillAvailableHeight: true,
          showExpandToggle: true,
          isExpanded: true,
          onToggleExpand: () => setState(() => _maximizedDetailEditor = null),
          onUploadImage: _uploadInlineImage,
          onChanged: () => setState(() {}),
          footer: buildAllowedValueChipsFooter(resField, _resolucionCtrl),
        ),
      );
    }

    if (activeMaximizedDetail == 'certificacion' &&
        certField != null &&
        !certField.isBoolean) {
      return wrapMaximizedEditor(
        DevOpsMarkdownEditor(
          key: ValueKey('wi-dyn-${s.id}-${certField.referenceName}'),
          title: certField.name,
          referenceName: certField.referenceName,
          icon: Icons.verified_outlined,
          controller: _certificacionCtrl,
          hintText: 'Escribe ${certField.name.toLowerCase()} en Markdown...',
          isModified: _certificacionCtrl.text != _origCertificacion,
          fillAvailableHeight: true,
          showExpandToggle: true,
          isExpanded: true,
          onToggleExpand: () => setState(() => _maximizedDetailEditor = null),
          onUploadImage: _uploadInlineImage,
          onChanged: () => setState(() {}),
          footer: buildAllowedValueChipsFooter(certField, _certificacionCtrl),
        ),
      );
    }

    return Column(
      children: [
        // Barra compacta de control de secciones (Colapsar todo / Expandir todo)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: isDark
                ? cs.surfaceContainerLow.withValues(alpha: 0.45)
                : cs.surfaceContainerLow.withValues(alpha: 0.7),
            border: Border(
              bottom: BorderSide(
                color: cs.outlineVariant.withValues(alpha: isDark ? 0.25 : 0.4),
              ),
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.view_agenda_outlined,
                size: 14,
                color: cs.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Secciones (${_kDetailSectionIds.length - _collapsedSections.length}/${_kDetailSectionIds.length} visibles)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              TextButton.icon(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _toggleAllDetailSections,
                icon: Icon(
                  allCollapsed
                      ? Icons.unfold_more_rounded
                      : Icons.unfold_less_rounded,
                  size: 15,
                ),
                label: Text(
                  allCollapsed ? 'Expandir todo' : 'Colapsar todo',
                  style: const TextStyle(
                    fontSize: 11.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              // 1. Resumen rápido de metadatos (colapsable)
              _buildCollapsibleSection(
                context,
                sectionId: 'resumen',
                icon: Icons.badge_outlined,
                title: 'RESUMEN Y METADATOS',
                trailing: s.priority != null
                    ? _PriorityPill(priority: s.priority!)
                    : null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        _AuthorAvatar(
                          name: s.assignedTo ?? 'Sin asignar',
                          radius: 14,
                          muted: s.assignedTo == null,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'ASIGNADO A',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.6,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                s.assignedTo ?? 'Sin asignar',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (s.assignedToEmail != null &&
                                  s.assignedToEmail!.isNotEmpty)
                                Text(
                                  s.assignedToEmail!,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: cs.onSurfaceVariant,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (s.iterationPath != null ||
                        s.areaPath != null ||
                        s.changedDate != null ||
                        s.reason != null) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Divider(
                          height: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.35),
                        ),
                      ),
                      Wrap(
                        spacing: 12,
                        runSpacing: 10,
                        children: [
                          if (s.iterationPath != null)
                            _MetaTile(
                              icon: Icons.repeat_rounded,
                              label: 'ITERACIÓN',
                              value: s.iterationPath!,
                            ),
                          if (s.areaPath != null)
                            _MetaTile(
                              icon: Icons.account_tree_outlined,
                              label: 'ÁREA',
                              value: s.areaPath!,
                            ),
                          if (s.changedDate != null)
                            _MetaTile(
                              icon: Icons.schedule_rounded,
                              label: 'ÚLTIMO CAMBIO',
                              value: _formatDateLabel(s.changedDate),
                              tooltip: _formatFullDate(s.changedDate),
                            ),
                          if (s.reason != null)
                            _MetaTile(
                              icon: Icons.info_outline_rounded,
                              label: 'MOTIVO',
                              value: s.reason!,
                            ),
                        ],
                      ),
                    ],
                    if (_history != null &&
                        _history!.participants.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Divider(
                          height: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.35),
                        ),
                      ),
                      _buildDetailParticipantsStrip(
                        cs,
                        isDark,
                        _history!.participants,
                      ),
                    ],
                  ],
                ),
              ),

              // 2. Estado y transición (colapsable)
              const SizedBox(height: 12),
              _buildCollapsibleSection(
                context,
                sectionId: 'estado',
                icon: Icons.swap_horiz_rounded,
                title: 'ESTADO DEL WORK ITEM',
                trailing: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    'rev ${s.rev}',
                    style: TextStyle(
                      fontSize: 10,
                      color: cs.onSurfaceVariant,
                      fontFamily: 'Consolas',
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 3,
                          child: suggestedStates.isNotEmpty
                              ? _buildStateDropdown(
                                  context,
                                  currentState: s.state,
                                  suggestedStates: suggestedStates,
                                  labelText: metadataStates.isNotEmpty
                                      ? 'Estado (${_metadata!.workItemType})'
                                      : 'Estado',
                                )
                              : TextField(
                                  controller: _estadoCtrl,
                                  onChanged: (_) => setState(() {}),
                                  decoration: _styledInputDecoration(
                                    context,
                                    labelText: metadataStates.isNotEmpty
                                        ? 'Estado (${_metadata!.workItemType})'
                                        : 'Nuevo estado',
                                    hintText:
                                        'Ej. Por Hacer, En Curso, Hecho...',
                                  ),
                                ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: _motivoCtrl,
                            decoration: _styledInputDecoration(
                              context,
                              labelText: 'Motivo (opcional)',
                              hintText: 'Ej. Listo para QA, Bloqueado...',
                              helperText:
                                  'Se registra en System.Reason y en el historial de la revisión.',
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_estadoCtrl.text.trim().isNotEmpty &&
                        _estadoCtrl.text.trim().toLowerCase() !=
                            s.state.trim().toLowerCase()) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(
                            alpha: isDark ? 0.14 : 0.08,
                          ),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: cs.primary.withValues(alpha: 0.28),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.compare_arrows_rounded,
                              size: 14,
                              color: cs.primary,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              s.state,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Icon(
                                Icons.arrow_forward_rounded,
                                size: 13,
                                color: cs.primary,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                _estadoCtrl.text.trim(),
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: cs.primary,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    DevOpsMarkdownEditor(
                      key: ValueKey('wi-state-comment-${s.id}'),
                      title: 'Comentario del cambio de estado (opcional)',
                      referenceName: 'System.History',
                      helperText:
                          'Se registra en Discussion / Comentarios (System.History) junto al cambio de estado.',
                      icon: Icons.chat_bubble_outline_rounded,
                      controller: _estadoComentarioCtrl,
                      hintText:
                          'Escribe el contexto del cambio de estado en Markdown (@ para mencionar, Ctrl+V o arrastra imágenes)...',
                      emptyPreviewText:
                          'Sin comentario para este cambio de estado.',
                      startInPreviewWhenNotEmpty: false,
                      minLines: 3,
                      maxLines: 8,
                      showExpandToggle: true,
                      isExpanded: false,
                      onToggleExpand: () =>
                          setState(() => _maximizedDetailEditor = 'estado'),
                      onUploadImage: _uploadInlineImage,
                      mentionUsers: DevOpsUserMentionService.mentionsFromDetail(
                        detail,
                        participants: _history?.participants,
                      ),
                      onSearchMentions: _searchMentions,
                      suggestedMentions: _localMentionSuggestions,
                      mentionTracker: _stateCommentMentionTracker,
                      onChanged: () => setState(() {}),
                    ),
                    const SizedBox(height: 8),
                    stateActionRow,
                  ],
                ),
              ),

              // 3. Contenido principal en editores Markdown inline (colapsable)
              const SizedBox(height: 12),
              if (_needsMesaAyudaClosureNow) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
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
                          'Ticket de Mesa de Ayuda cerrado sin detalle técnico en System Info (opcional).',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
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
                        icon: const Icon(Icons.edit_note_rounded, size: 15),
                        label: const Text(
                          'Completar cierre técnico',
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
                  isClosedOrDoneState(_estadoCtrl.text)) ...[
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
                          style: TextStyle(fontSize: 11.8, color: cs.onSurface),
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
              _buildCollapsibleSection(
                context,
                sectionId: 'contenido',
                icon: Icons.article_outlined,
                title: 'CONTENIDO DEL WORK ITEM',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showDescription) ...[
                      DevOpsMarkdownEditor(
                        key: ValueKey('wi-desc-${s.id}'),
                        title: 'Descripción',
                        referenceName: 'System.Description',
                        icon: Icons.notes_rounded,
                        controller: _descripcionCtrl,
                        hintText:
                            'Escribe la descripción en Markdown (soporta encabezados, listas, código, enlaces e imágenes)...',
                        isModified: _descripcionCtrl.text != _origDescripcion,
                        showExpandToggle: true,
                        isExpanded: false,
                        onToggleExpand: () => setState(
                          () => _maximizedDetailEditor = 'descripcion',
                        ),
                        onUploadImage: _uploadInlineImage,
                        onChanged: () => setState(() {}),
                      ),
                    ],
                    if (reproField != null) ...[
                      if (showDescription) const SizedBox(height: 12),
                      DevOpsMarkdownEditor(
                        key: ValueKey(
                          'wi-repro-${s.id}-${reproField.referenceName}',
                        ),
                        title: reproField.name.isNotEmpty
                            ? reproField.name
                            : 'Pasos para reproducir',
                        referenceName: reproField.referenceName,
                        icon: Icons.bug_report_outlined,
                        controller: _reproStepsCtrl,
                        hintText:
                            'Describe los pasos para reproducir en Markdown...',
                        isModified: _reproStepsCtrl.text != _origReproSteps,
                        showExpandToggle: true,
                        isExpanded: false,
                        onToggleExpand: () => setState(
                          () => _maximizedDetailEditor = 'reproSteps',
                        ),
                        onUploadImage: _uploadInlineImage,
                        onChanged: () => setState(() {}),
                      ),
                    ],
                    if (sysInfoField != null) ...[
                      if (showDescription || reproField != null)
                        const SizedBox(height: 12),
                      DevOpsMarkdownEditor(
                        key: ValueKey(
                          'wi-sysinfo-${s.id}-${sysInfoField.referenceName}',
                        ),
                        title: sysInfoField.name.isNotEmpty
                            ? sysInfoField.name
                            : 'System Info',
                        referenceName: sysInfoField.referenceName,
                        icon: Icons.memory_rounded,
                        controller: _systemInfoCtrl,
                        hintText:
                            'Información técnica del sistema / detalle de cierre técnico en Markdown...',
                        isModified: _systemInfoCtrl.text != _origSystemInfo,
                        showExpandToggle: true,
                        isExpanded: false,
                        onToggleExpand: () => setState(
                          () => _maximizedDetailEditor = 'systemInfo',
                        ),
                        onUploadImage: _uploadInlineImage,
                        onChanged: () => setState(() {}),
                      ),
                    ],
                    if (showAc) ...[
                      if (showDescription ||
                          reproField != null ||
                          sysInfoField != null)
                        const SizedBox(height: 12),
                      DevOpsMarkdownEditor(
                        key: ValueKey('wi-ac-${s.id}-${acField.referenceName}'),
                        title: acField.name.isNotEmpty
                            ? acField.name
                            : 'Criterios de Aceptación',
                        referenceName: acField.referenceName,
                        icon: Icons.fact_check_outlined,
                        controller: _criteriosAceptacionCtrl,
                        hintText:
                            'Escribe los criterios de aceptación en Markdown...',
                        isModified:
                            _criteriosAceptacionCtrl.text !=
                            _origCriteriosAceptacion,
                        showExpandToggle: true,
                        isExpanded: false,
                        onToggleExpand: () => setState(
                          () => _maximizedDetailEditor = 'criterios',
                        ),
                        onUploadImage: _uploadInlineImage,
                        onChanged: () => setState(() {}),
                      ),
                    ],
                    if (resField != null) ...[
                      const SizedBox(height: 12),
                      _buildDynamicFieldEditor(
                        field: resField,
                        controller: _resolucionCtrl,
                        icon: Icons.build_circle_outlined,
                        isModified: _resolucionCtrl.text != _origResolucion,
                        showExpandToggle: true,
                        onToggleExpand: () => setState(
                          () => _maximizedDetailEditor = 'resolucion',
                        ),
                      ),
                    ],
                    if (certField != null) ...[
                      const SizedBox(height: 12),
                      _buildDynamicFieldEditor(
                        field: certField,
                        controller: _certificacionCtrl,
                        icon: Icons.verified_outlined,
                        boolValue: _certificacionBoolValue,
                        isModified: certField.isBoolean
                            ? (_certificacionBoolValue !=
                                      _origCertificacionBool &&
                                  _certificacionBoolValue != null)
                            : (_certificacionCtrl.text != _origCertificacion),
                        onBoolChanged: (v) =>
                            setState(() => _certificacionBoolValue = v),
                        showExpandToggle: true,
                        onToggleExpand: () => setState(
                          () => _maximizedDetailEditor = 'certificacion',
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              // 4. Propiedades, asignación, etiquetas y clasificación (colapsable)
              const SizedBox(height: 12),
              _buildCollapsibleSection(
                context,
                sectionId: 'propiedades',
                icon: Icons.tune_rounded,
                title: 'PROPIEDADES Y CLASIFICACIÓN',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _asignadoCtrl,
                            enabled: !_clearAsignado,
                            onChanged: (_) => setState(() {}),
                            decoration: _styledInputDecoration(
                              context,
                              labelText: 'Asignado a (nombre o correo)',
                              hintText: 'correo@humano.com.do',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilterChip(
                          label: const Text(
                            'Desasignar',
                            style: TextStyle(fontSize: 11.5),
                          ),
                          selected: _clearAsignado,
                          onSelected: (v) => setState(() => _clearAsignado = v),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _agregarTagsCtrl,
                            onChanged: (_) => setState(() {}),
                            decoration: _styledInputDecoration(
                              context,
                              labelText: 'Agregar tags (coma)',
                              hintText: 'Pase, QA-OK',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: _quitarTagsCtrl,
                            onChanged: (_) => setState(() {}),
                            decoration: _styledInputDecoration(
                              context,
                              labelText: 'Quitar tags (coma)',
                              hintText: 'Pendiente',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _iterationCtrl,
                      onChanged: (_) => setState(() {}),
                      decoration: _styledInputDecoration(
                        context,
                        labelText: 'Iteration Path',
                        hintText: r'SirWeb\Sprint 12',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: TextField(
                            controller: _areaCtrl,
                            onChanged: (_) => setState(() {}),
                            decoration: _styledInputDecoration(
                              context,
                              labelText: 'Area Path',
                            ),
                          ),
                        ),
                        if (_supportsPriority) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 1,
                            child: _buildPriorityInput(context),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),

              // 5. Otros campos personalizados del Work Item + JSON avanzado (colapsable)
              const SizedBox(height: 12),
              _buildCollapsibleSection(
                context,
                sectionId: 'otros',
                icon: Icons.list_alt_rounded,
                title: 'OTROS CAMPOS DEL WORK ITEM (${otherFields.length})',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (otherFields.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          'No hay campos personalizados adicionales con valor en este Work Item.',
                          style: TextStyle(
                            fontSize: 11.8,
                            color: cs.onSurfaceVariant,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      )
                    else
                      ...otherFields.map((entry) {
                        final label = _labelForExtraField(entry.key);
                        final rawStr = entry.value.toString();
                        final isRich =
                            containsDevOpsHtml(rawStr) || rawStr.length > 100;
                        return Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: isDark
                                ? cs.surfaceContainerHighest.withValues(
                                    alpha: 0.22,
                                  )
                                : cs.surfaceContainerLow.withValues(
                                    alpha: 0.65,
                                  ),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: cs.outlineVariant.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Tooltip(
                                message: entry.key,
                                child: Text(
                                  label,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              if (isRich)
                                DevOpsMarkdownView(data: rawStr, fontSize: 12)
                              else
                                SelectableText(
                                  rawStr,
                                  style: TextStyle(
                                    fontSize: 12.2,
                                    color: cs.onSurface,
                                  ),
                                ),
                            ],
                          ),
                        );
                      }),
                    if (emptyMetaFields.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Campos disponibles en ${_metadata?.workItemType ?? s.workItemType} (clic para agregar al JSON):',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: emptyMetaFields.take(18).map((field) {
                          return Tooltip(
                            message: field.referenceName,
                            child: ActionChip(
                              avatar: Icon(
                                Icons.add_rounded,
                                size: 14,
                                color: cs.primary,
                              ),
                              label: Text(
                                field.name.isNotEmpty
                                    ? field.name
                                    : field.referenceName,
                                style: const TextStyle(fontSize: 11),
                              ),
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              onPressed: () => _prefillFieldInExtraJson(field),
                            ),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 10),
                    ],
                    const SizedBox(height: 4),
                    TextField(
                      controller: _camposAdicionalesCtrl,
                      maxLines: 2,
                      onChanged: (_) => setState(() {}),
                      style: const TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 12,
                      ),
                      decoration: _styledInputDecoration(
                        context,
                        labelText: 'Campos adicionales JSON (opcional)',
                        hintText: '{"Custom.Ambiente": "QA"}',
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),

        // Barra inferior sticky de guardado para cambios en campos/contenido
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          decoration: BoxDecoration(
            color: hasPending
                ? cs.primaryContainer.withValues(alpha: isDark ? 0.30 : 0.45)
                : (isDark
                      ? cs.surfaceContainerLow.withValues(alpha: 0.85)
                      : cs.surfaceContainerLow),
            border: Border(
              top: BorderSide(
                color: hasPending
                    ? cs.primary.withValues(alpha: 0.45)
                    : cs.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hasPending) ...[
                DevOpsMarkdownEditor(
                  key: ValueKey('wi-patch-comment-${s.id}'),
                  title: 'Comentario de auditoría (opcional)',
                  referenceName: 'System.History',
                  helperText:
                      'Se registra en Discussion / Comentarios al guardar los campos modificados.',
                  icon: Icons.history_edu_outlined,
                  controller: _patchComentarioCtrl,
                  hintText:
                      'Motivo de la actualización en Markdown (@ para mencionar, Ctrl+V o arrastra imágenes)...',
                  emptyPreviewText: 'Sin comentario de auditoría.',
                  startInPreviewWhenNotEmpty: false,
                  minLines: 2,
                  maxLines: 5,
                  showExpandToggle: true,
                  isExpanded: false,
                  onToggleExpand: () =>
                      setState(() => _maximizedDetailEditor = 'auditoria'),
                  onUploadImage: _uploadInlineImage,
                  mentionUsers: DevOpsUserMentionService.mentionsFromDetail(
                    detail,
                    participants: _history?.participants,
                  ),
                  onSearchMentions: _searchMentions,
                  suggestedMentions: _localMentionSuggestions,
                  mentionTracker: _patchCommentMentionTracker,
                  onChanged: () => setState(() {}),
                ),
                const SizedBox(height: 8),
              ],
              patchActionRow,
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDynamicFieldEditor({
    required AzureDevOpsWorkItemFieldDefinition field,
    required TextEditingController controller,
    IconData? icon,
    bool? boolValue,
    bool isModified = false,
    ValueChanged<bool>? onBoolChanged,
    bool showExpandToggle = false,
    VoidCallback? onToggleExpand,
  }) {
    final cs = Theme.of(context).colorScheme;
    if (field.isBoolean && onBoolChanged != null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isModified
                ? cs.tertiary.withValues(alpha: 0.7)
                : cs.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 15, color: cs.primary),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Tooltip(
                message: field.referenceName,
                child: Text(
                  field.name,
                  style: const TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            Switch(value: boolValue ?? false, onChanged: onBoolChanged),
          ],
        ),
      );
    }

    // Resolución y Certificación siempre usan el editor Markdown uniforme;
    // si además tienen allowedValues, se muestran chips como atajos debajo.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DevOpsMarkdownEditor(
          key: ValueKey('wi-dyn-${_detail?.summary.id}-${field.referenceName}'),
          title: field.name,
          referenceName: field.referenceName,
          icon: icon,
          controller: controller,
          hintText: 'Escribe ${field.name.toLowerCase()} en Markdown...',
          isModified: isModified,
          showExpandToggle: showExpandToggle,
          isExpanded: false,
          onToggleExpand: onToggleExpand,
          minLines: 4,
          maxLines: 14,
          onUploadImage: _uploadInlineImage,
          onChanged: () => setState(() {}),
        ),
        if (field.allowedValues.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: field.allowedValues.map((val) {
              final selected =
                  controller.text.trim().toLowerCase() == val.toLowerCase();
              return ChoiceChip(
                label: Text(val, style: const TextStyle(fontSize: 11)),
                selected: selected,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => setState(() => controller.text = val),
              );
            }).toList(),
          ),
        ],
      ],
    );
  }

  void _toggleDetailSection(String sectionId) {
    setState(() {
      if (_collapsedSections.contains(sectionId)) {
        _collapsedSections.remove(sectionId);
      } else {
        _collapsedSections.add(sectionId);
      }
    });
  }

  void _toggleAllDetailSections() {
    setState(() {
      final allCollapsed = _kDetailSectionIds.every(
        (id) => _collapsedSections.contains(id),
      );
      if (allCollapsed) {
        _collapsedSections.clear();
      } else {
        _collapsedSections.addAll(_kDetailSectionIds);
      }
    });
  }

  Widget _buildCollapsibleSection(
    BuildContext context, {
    required String sectionId,
    required IconData icon,
    required String title,
    required Widget child,
    Widget? trailing,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final isCollapsed = _collapsedSections.contains(sectionId);

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerLow.withValues(alpha: 0.72)
            : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.55),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: isDark
                ? Colors.white.withValues(alpha: 0.025)
                : Colors.black.withValues(alpha: 0.02),
            child: InkWell(
              onTap: () => _toggleDetailSection(sectionId),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                child: Row(
                  children: [
                    Icon(
                      isCollapsed
                          ? Icons.keyboard_arrow_right_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      size: 18,
                      color: cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Icon(icon, size: 15, color: cs.primary),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.55,
                          color: cs.onSurface,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (trailing != null) ...[
                      const SizedBox(width: 8),
                      trailing,
                    ],
                  ],
                ),
              ),
            ),
          ),
          if (!isCollapsed) ...[
            Divider(
              height: 1,
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.25 : 0.4),
            ),
            Padding(padding: const EdgeInsets.all(12), child: child),
          ],
        ],
      ),
    );
  }

  Widget _buildCommentsTab(AzureDevOpsWorkItemDetail detail) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final currentUser = AzureDevOpsAuthService.resolveCurrentUser()
        .toLowerCase();

    bool isOwnComment(AzureDevOpsComment c) {
      if (currentUser.isEmpty) return false;
      final mail = (c.createdByEmail ?? '').toLowerCase();
      final name = (c.createdBy ?? '').toLowerCase();
      return mail.startsWith('$currentUser@') ||
          mail == currentUser ||
          name == currentUser;
    }

    final composerFooter = Row(
      children: [
        Tooltip(
          message: 'Enviar notificación a los involucrados del Work Item',
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () =>
                setState(() => _notificarComentario = !_notificarComentario),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
              decoration: BoxDecoration(
                color: _notificarComentario
                    ? cs.primary.withValues(alpha: isDark ? 0.18 : 0.10)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: _notificarComentario
                      ? cs.primary.withValues(alpha: 0.4)
                      : cs.outlineVariant.withValues(alpha: 0.4),
                  width: 0.8,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _notificarComentario
                        ? Icons.notifications_active_outlined
                        : Icons.notifications_off_outlined,
                    size: 13.5,
                    color: _notificarComentario
                        ? cs.primary
                        : cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    'Notificar',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: _notificarComentario
                          ? cs.primary
                          : cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(
              alpha: isDark ? 0.35 : 0.55,
            ),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            'Ctrl+Enter',
            style: TextStyle(
              fontSize: 9.5,
              fontFamily: 'Consolas',
              color: cs.onSurfaceVariant,
            ),
          ),
        ),
        const Spacer(),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          onPressed: (_submitting || _comentarioCtrl.text.trim().isEmpty)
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
            'Comentar #${detail.summary.id}',
            style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );

    final composerWidget = Container(
      color: isDark ? const Color(0xFF17181E) : cs.surfaceContainerLow,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: DevOpsMarkdownEditor(
        key: ValueKey('wi-comment-composer-${detail.summary.id}'),
        title: 'Nuevo comentario',
        referenceName: 'System.History',
        helperText:
            'Se publica en Discussion / Comentarios. Pega imágenes (Ctrl+V) o arrástralas aquí.',
        icon: Icons.chat_bubble_outline_rounded,
        controller: _comentarioCtrl,
        focusNode: _comentarioFocusNode,
        hintText:
            'Escribe un comentario en Markdown... (usa @ para mencionar, Ctrl+V o arrastra imágenes)',
        emptyPreviewText: 'Nada que previsualizar aún...',
        startInPreviewWhenNotEmpty: false,
        minLines: 6,
        maxLines: 14,
        fillAvailableHeight: _commentComposerMaximized,
        showExpandToggle: true,
        isExpanded: _commentComposerMaximized,
        onToggleExpand: () => setState(
          () => _commentComposerMaximized = !_commentComposerMaximized,
        ),
        onSubmitShortcut: () {
          if (!_submitting && _comentarioCtrl.text.trim().isNotEmpty) {
            _submitComment();
          }
        },
        onUploadImage: _uploadInlineImage,
        mentionUsers: DevOpsUserMentionService.mentionsFromDetail(
          detail,
          participants: _history?.participants,
        ),
        onSearchMentions: _searchMentions,
        suggestedMentions: _localMentionSuggestions,
        mentionTracker: _commentMentionTracker,
        footer: composerFooter,
      ),
    );

    return Column(
      children: [
        if (!_commentComposerMaximized) ...[
          Expanded(
            child: detail.comments.isEmpty
                ? Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 22,
                          vertical: 20,
                        ),
                        constraints: const BoxConstraints(maxWidth: 340),
                        decoration: BoxDecoration(
                          color: isDark
                              ? cs.surfaceContainerLow
                              : cs.surfaceContainerLowest,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: cs.outlineVariant.withValues(
                              alpha: isDark ? 0.35 : 0.55,
                            ),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: cs.primary.withValues(
                                  alpha: isDark ? 0.16 : 0.1,
                                ),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.chat_bubble_outline_rounded,
                                size: 20,
                                color: cs.primary,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Sin comentarios registrados.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: cs.onSurface,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Usa el editor inferior para iniciar la conversación. Soporta formato Markdown e imágenes.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 1.35,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
                    itemCount: detail.comments.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final c = detail.comments[index];
                      final author =
                          c.createdBy ?? c.createdByEmail ?? 'Usuario';
                      final isMine = isOwnComment(c);
                      final isEdited =
                          c.modifiedDate != null &&
                          c.createdDate != null &&
                          c.modifiedDate != c.createdDate;
                      final relTime = _formatDateLabel(c.createdDate);
                      final fullTime = _formatFullDate(c.createdDate);

                      return Container(
                        decoration: BoxDecoration(
                          color: isMine
                              ? cs.primaryContainer.withValues(
                                  alpha: isDark ? 0.22 : 0.28,
                                )
                              : (isDark
                                    ? const Color(0xFF22242B)
                                    : cs.surfaceContainerLowest),
                          borderRadius: BorderRadius.circular(11),
                          border: Border.all(
                            color: isMine
                                ? cs.primary.withValues(alpha: 0.4)
                                : cs.outlineVariant.withValues(
                                    alpha: isDark ? 0.35 : 0.55,
                                  ),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(
                                alpha: isDark ? 0.22 : 0.04,
                              ),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Encabezado del comentario
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: isMine
                                    ? cs.primary.withValues(
                                        alpha: isDark ? 0.14 : 0.08,
                                      )
                                    : (isDark
                                          ? Colors.white.withValues(alpha: 0.03)
                                          : Colors.black.withValues(
                                              alpha: 0.025,
                                            )),
                                border: Border(
                                  bottom: BorderSide(
                                    color: cs.outlineVariant.withValues(
                                      alpha: 0.3,
                                    ),
                                  ),
                                ),
                              ),
                              child: Row(
                                children: [
                                  _AuthorAvatar(name: author, radius: 11),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            author,
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: cs.onSurface,
                                            ),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        if (isMine) ...[
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 5,
                                              vertical: 1,
                                            ),
                                            decoration: BoxDecoration(
                                              color: cs.primary.withValues(
                                                alpha: 0.18,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(4),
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
                                        ],
                                        if (isEdited) ...[
                                          const SizedBox(width: 6),
                                          Text(
                                            '(editado)',
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontStyle: FontStyle.italic,
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (relTime.isNotEmpty)
                                    Tooltip(
                                      message: fullTime,
                                      child: Text(
                                        relTime,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  const SizedBox(width: 4),
                                  Tooltip(
                                    message: 'Copiar comentario',
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(4),
                                      onTap: () {
                                        Clipboard.setData(
                                          ClipboardData(
                                            text:
                                                normalizeDevOpsRichTextToMarkdown(
                                                  c.text,
                                                ),
                                          ),
                                        );
                                        AppToast.info(
                                          'Comentario copiado al portapapeles.',
                                        );
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.all(3),
                                        child: Icon(
                                          Icons.copy_rounded,
                                          size: 13,
                                          color: cs.onSurfaceVariant.withValues(
                                            alpha: 0.75,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (c.id > 0) ...[
                                    const SizedBox(width: 2),
                                    Tooltip(
                                      message: 'Eliminar comentario',
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(4),
                                        onTap: _deletingCommentId != null
                                            ? null
                                            : () => _deleteComment(
                                                c,
                                                isMine: isMine,
                                              ),
                                        child: Padding(
                                          padding: const EdgeInsets.all(3),
                                          child: _deletingCommentId == c.id
                                              ? SizedBox(
                                                  width: 13,
                                                  height: 13,
                                                  child:
                                                      CircularProgressIndicator(
                                                        strokeWidth: 1.8,
                                                        color: cs.error,
                                                      ),
                                                )
                                              : Icon(
                                                  Icons.delete_outline_rounded,
                                                  size: 13.5,
                                                  color: cs.error.withValues(
                                                    alpha:
                                                        _deletingCommentId !=
                                                            null
                                                        ? 0.35
                                                        : 0.8,
                                                  ),
                                                ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            // Cuerpo Markdown / HTML renderizado
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
                              child: DevOpsMarkdownView(
                                data: c.text,
                                fontSize: 12.5,
                                lineHeight: 1.48,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.4)),
          composerWidget,
        ] else
          Expanded(child: composerWidget),
      ],
    );
  }

  String _formatFileSize(int? bytes) {
    if (bytes == null || bytes < 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  IconData _iconForFileName(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.pdf')) return Icons.picture_as_pdf_outlined;
    if (lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.webp')) {
      return Icons.image_outlined;
    }
    if (lower.endsWith('.xls') ||
        lower.endsWith('.xlsx') ||
        lower.endsWith('.csv')) {
      return Icons.table_chart_outlined;
    }
    if (lower.endsWith('.sql') ||
        lower.endsWith('.pls') ||
        lower.endsWith('.json') ||
        lower.endsWith('.xml') ||
        lower.endsWith('.yaml') ||
        lower.endsWith('.yml')) {
      return Icons.code_rounded;
    }
    if (lower.endsWith('.zip') ||
        lower.endsWith('.rar') ||
        lower.endsWith('.7z')) {
      return Icons.folder_zip_outlined;
    }
    return Icons.insert_drive_file_outlined;
  }

  Widget _buildAttachmentsTab(AzureDevOpsWorkItemDetail detail) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final attachments = detail.attachments;

    final attachmentComposer = Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerLow.withValues(alpha: 0.8)
            : cs.surfaceContainerLow,
        border: _attachmentCommentMaximized
            ? null
            : Border(
                top: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
      ),
      child: DevOpsMarkdownEditor(
        key: ValueKey('wi-attach-comment-${detail.summary.id}'),
        title: 'Comentario del adjunto (opcional)',
        referenceName: 'AttachedFile.attributes.comment',
        helperText:
            'Se guarda como descripción del archivo en Adjuntos (no crea un comentario en Discussion).',
        icon: Icons.attach_file_rounded,
        controller: _adjuntoComentarioCtrl,
        hintText: 'Ej. Evidencia de certificación QA...',
        emptyPreviewText: 'Sin descripción del adjunto.',
        startInPreviewWhenNotEmpty: false,
        minLines: 2,
        maxLines: 5,
        fillAvailableHeight: _attachmentCommentMaximized,
        showExpandToggle: true,
        isExpanded: _attachmentCommentMaximized,
        onToggleExpand: () => setState(
          () => _attachmentCommentMaximized = !_attachmentCommentMaximized,
        ),
        onUploadImage: _uploadInlineImage,
        mentionUsers: DevOpsUserMentionService.mentionsFromDetail(
          detail,
          participants: _history?.participants,
        ),
        onSearchMentions: _searchMentions,
        suggestedMentions: _localMentionSuggestions,
        mentionTracker: _attachCommentMentionTracker,
        onChanged: () => setState(() {}),
        footer: Row(
          children: [
            Checkbox(
              value: _notificarAdjunto,
              visualDensity: VisualDensity.compact,
              onChanged: (v) => setState(() => _notificarAdjunto = v ?? true),
            ),
            const Expanded(
              child: Text(
                'Notificar involucrados',
                style: TextStyle(fontSize: 12),
              ),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              onPressed: _uploadingAttachment
                  ? null
                  : _pickAndUploadAttachments,
              icon: _uploadingAttachment
                  ? const SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.upload_file_rounded, size: 15),
              label: const Text('Adjuntar archivo'),
            ),
          ],
        ),
      ),
    );

    return Column(
      children: [
        if (_uploadingAttachment)
          LinearProgressIndicator(
            key: const ValueKey('wi_panel_attachment_upload_progress'),
            minHeight: 2.5,
            backgroundColor: cs.primary.withValues(alpha: 0.14),
          ),
        if (!_attachmentCommentMaximized) ...[
          Expanded(
            child: attachments.isEmpty
                ? Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 22,
                          vertical: 20,
                        ),
                        constraints: const BoxConstraints(maxWidth: 340),
                        decoration: BoxDecoration(
                          color: isDark
                              ? cs.surfaceContainerLow
                              : cs.surfaceContainerLowest,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: cs.outlineVariant.withValues(
                              alpha: isDark ? 0.35 : 0.55,
                            ),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: cs.primary.withValues(
                                  alpha: isDark ? 0.16 : 0.1,
                                ),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.attach_file_rounded,
                                size: 20,
                                color: cs.primary,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'Sin archivos adjuntos en este Work Item.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: cs.onSurface,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Adjunta capturas, logs o evidencia de pruebas directamente al Work Item.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 1.35,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.tonalIcon(
                              onPressed: _uploadingAttachment
                                  ? null
                                  : _pickAndUploadAttachments,
                              icon: const Icon(
                                Icons.upload_file_rounded,
                                size: 15,
                              ),
                              label: const Text(
                                'Adjuntar archivo',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: attachments.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final att = attachments[index];
                      final isBusy = _busyAttachmentId == att.id;
                      final sizeLabel = _formatFileSize(att.size);
                      return Material(
                        elevation: isDark ? 0 : 0.6,
                        shadowColor: cs.shadow.withValues(alpha: 0.12),
                        color: isDark
                            ? cs.surfaceContainerLow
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
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        att.fileName,
                                        style: const TextStyle(
                                          fontSize: 12.2,
                                          fontWeight: FontWeight.w600,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if (sizeLabel.isNotEmpty ||
                                          (att.comment != null &&
                                              att.comment!.isNotEmpty))
                                        Text(
                                          [
                                            if (sizeLabel.isNotEmpty) sizeLabel,
                                            if (att.comment != null &&
                                                att.comment!.isNotEmpty)
                                              att.comment!,
                                          ].join(' · '),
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
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    child: SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  )
                                else ...[
                                  IconButton(
                                    tooltip: 'Visualizar archivo',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(
                                      Icons.visibility_outlined,
                                      size: 17,
                                    ),
                                    onPressed: att.id.isEmpty
                                        ? null
                                        : () =>
                                              showAzureDevOpsAttachmentPreviewDialog(
                                                context,
                                                project:
                                                    _detail?.summary.project,
                                                attachment: att,
                                              ),
                                  ),
                                  IconButton(
                                    tooltip: 'Descargar archivo',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(
                                      Icons.download_rounded,
                                      size: 17,
                                    ),
                                    onPressed: att.id.isEmpty
                                        ? null
                                        : () => _downloadAttachment(att),
                                  ),
                                  IconButton(
                                    tooltip: 'Eliminar adjunto',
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
          attachmentComposer,
        ] else
          Expanded(child: attachmentComposer),
      ],
    );
  }

  Widget _buildRelationsAndPipelinesTab(AzureDevOpsWorkItemDetail detail) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final builds = _pipelines?.builds ?? const <AzureDevOpsBuildSummary>[];
    final releases =
        _pipelines?.releases ?? const <AzureDevOpsReleaseSummary>[];

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (_pipelinesWarning != null) ...[
          Container(
            padding: const EdgeInsets.all(10),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: Colors.orange.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.warning_amber_rounded,
                  size: 16,
                  color: Colors.orange,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Builds/Releases no disponibles: $_pipelinesWarning',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
              ],
            ),
          ),
        ],

        _SectionHeaderLabel(
          icon: Icons.build_circle_outlined,
          title: 'BUILDS RECIENTES (${builds.length})',
        ),
        const SizedBox(height: 8),
        if (builds.isEmpty)
          Text(
            'No se encontraron builds asociados.',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          )
        else
          ...builds.map((b) {
            final statusInfo = _pipelineStatusVisual(b.result ?? b.status);
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF22242B)
                    : cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(width: 4, color: statusInfo.color),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
                        child: Row(
                          children: [
                            Icon(
                              statusInfo.icon,
                              size: 18,
                              color: statusInfo.color,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${b.definitionName ?? "Pipeline"} · #${b.buildNumber}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    [
                                      '${b.status}${b.result != null ? " (${b.result})" : ""}',
                                      if (b.sourceBranch != null)
                                        b.sourceBranch!.replaceFirst(
                                          'refs/heads/',
                                          '',
                                        ),
                                      if (b.requestedFor != null)
                                        b.requestedFor!,
                                    ].join(' · '),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (b.webUrl != null)
                              IconButton(
                                tooltip: 'Abrir Build',
                                iconSize: 16,
                                visualDensity: VisualDensity.compact,
                                onPressed: () => _openExternalUrl(b.webUrl),
                                icon: const Icon(Icons.open_in_new_rounded),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),

        const SizedBox(height: 14),
        _SectionHeaderLabel(
          icon: Icons.rocket_launch_outlined,
          title: 'CLASSIC RELEASES (${releases.length})',
        ),
        const SizedBox(height: 8),
        if (releases.isEmpty)
          Text(
            'No se encontraron releases asociados.',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          )
        else
          ...releases.map(
            (r) => Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF22242B)
                    : cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${r.definitionName ?? "Release"} · ${r.name}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (r.webUrl != null)
                        IconButton(
                          tooltip: 'Abrir Release',
                          iconSize: 15,
                          visualDensity: VisualDensity.compact,
                          onPressed: () => _openExternalUrl(r.webUrl),
                          icon: const Icon(Icons.open_in_new_rounded),
                        ),
                    ],
                  ),
                  if (r.environments.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      children: r.environments.map((env) {
                        final st = _pipelineStatusVisual(env.status);
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: st.color.withValues(
                              alpha: isDark ? 0.18 : 0.12,
                            ),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: st.color.withValues(alpha: 0.4),
                              width: 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(st.icon, size: 11.5, color: st.color),
                              const SizedBox(width: 4),
                              Text(
                                '${env.name}: ${env.status}',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: st.color,
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ],
              ),
            ),
          ),

        const SizedBox(height: 14),
        _SectionHeaderLabel(
          icon: Icons.link_rounded,
          title: 'RELACIONES (${detail.relations.length})',
        ),
        const SizedBox(height: 6),
        if (detail.relations.isEmpty)
          Text(
            'Sin relaciones vinculadas.',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          )
        else
          ...detail.relations.map(
            (rel) => Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF22242B)
                    : cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.link_rounded, size: 15, color: cs.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          rel.title ?? rel.rel,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          rel.rel,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Abrir enlace',
                    iconSize: 15,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _openExternalUrl(rel.url),
                    icon: const Icon(Icons.open_in_new_rounded),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  // ── Participantes e Historial ─────────────────────────────────────────────

  void _openHistoryFilteredByParticipant(
    AzureDevOpsWorkItemParticipant person,
  ) {
    setState(() {
      _historyPersonFilter = person.identityKey;
    });
    _tabController.animateTo(4);
  }

  Widget _buildDetailParticipantsStrip(
    ColorScheme cs,
    bool isDark,
    List<AzureDevOpsWorkItemParticipant> participants,
  ) {
    const maxVisible = 6;
    final visible = participants.take(maxVisible).toList();
    final extraCount = participants.length - visible.length;

    return Column(
      key: const ValueKey('wi_detail_participants_strip'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.groups_2_outlined, size: 13, color: cs.onSurfaceVariant),
            const SizedBox(width: 5),
            Text(
              'PARTICIPANTES (${participants.length})',
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
                color: cs.onSurfaceVariant,
              ),
            ),
            const Spacer(),
            InkWell(
              onTap: () => _tabController.animateTo(4),
              borderRadius: BorderRadius.circular(4),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Text(
                  'Ver historial',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: cs.primary,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final p in visible)
              Tooltip(
                message: [
                  p.displayName,
                  if (p.email != null && p.email!.isNotEmpty) p.email!,
                  if (p.roles.isNotEmpty) 'Roles: ${p.roles.join(', ')}',
                  'Clic para filtrar el historial por esta persona',
                ].join('\n'),
                child: InkWell(
                  key: ValueKey('wi_detail_participant_${p.identityKey}'),
                  onTap: () => _openHistoryFilteredByParticipant(p),
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(4, 3, 8, 3),
                    decoration: BoxDecoration(
                      color: isDark
                          ? cs.surfaceContainerHighest.withValues(alpha: 0.45)
                          : cs.surfaceContainerHighest.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _AuthorAvatar(name: p.displayName, radius: 10),
                        const SizedBox(width: 5),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 130),
                          child: Text(
                            p.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (extraCount > 0)
              InkWell(
                onTap: () => _tabController.animateTo(4),
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: cs.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '+$extraCount más',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: cs.primary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  bool _entryMatchesPersonFilter(
    AzureDevOpsWorkItemHistoryEntry entry,
    String? filterKey,
  ) {
    if (filterKey == null || filterKey.trim().isEmpty) return true;
    final target = filterKey.trim().toLowerCase();
    final email = entry.revisedByEmail?.trim().toLowerCase() ?? '';
    final name = entry.revisedBy?.trim().toLowerCase() ?? '';
    return (email.isNotEmpty && email == target) ||
        (name.isNotEmpty && name == target);
  }

  Widget _buildHistoryTab(AzureDevOpsWorkItemDetail detail) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final history =
        _history ?? AzureDevOpsWorkItemHistoryResult.fallbackFromDetail(detail);
    final participants = history.participants;

    final selectedParticipant = _historyPersonFilter == null
        ? null
        : participants
              .where((p) => p.identityKey == _historyPersonFilter)
              .firstOrNull;

    final filteredEntries = history.entries.where((entry) {
      if (!_entryMatchesPersonFilter(entry, _historyPersonFilter)) {
        return false;
      }
      if (_historyImportantOnly && !entry.hasImportantChanges) {
        return false;
      }
      return true;
    }).toList();

    return ListView(
      key: const ValueKey('wi_history_tab_listview'),
      padding: const EdgeInsets.all(14),
      children: [
        if (history.fromFallback)
          Container(
            key: const ValueKey('wi_history_fallback_banner'),
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: isDark ? 0.14 : 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.45)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 16,
                  color: isDark ? Colors.amber.shade300 : Colors.amber.shade900,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'El servidor aún no expone el historial completo de revisiones (/historial). '
                    'Mostrando participantes y actividad derivados de creación, asignación y comentarios.',
                    style: TextStyle(fontSize: 11.5, color: cs.onSurface),
                  ),
                ),
              ],
            ),
          ),

        // 1. Tarjeta de Participantes
        Container(
          key: const ValueKey('wi_history_participants_card'),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isDark ? cs.surfaceContainerLow : cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.groups_2_outlined, size: 15, color: cs.primary),
                  const SizedBox(width: 6),
                  Text(
                    'PARTICIPANTES DEL WORK ITEM (${participants.length})',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.5,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  if (_historyPersonFilter != null)
                    TextButton.icon(
                      key: const ValueKey('wi_history_clear_person_filter_btn'),
                      onPressed: () =>
                          setState(() => _historyPersonFilter = null),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      icon: const Icon(Icons.close_rounded, size: 13),
                      label: const Text(
                        'Ver todos',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (participants.isEmpty)
                Text(
                  'No se encontraron participantes registrados en este Work Item.',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final p in participants)
                      _buildParticipantCard(
                        cs: cs,
                        isDark: isDark,
                        participant: p,
                        selected: _historyPersonFilter == p.identityKey,
                        onTap: () {
                          setState(() {
                            _historyPersonFilter =
                                _historyPersonFilter == p.identityKey
                                ? null
                                : p.identityKey;
                          });
                        },
                      ),
                  ],
                ),
            ],
          ),
        ),

        const SizedBox(height: 12),

        // 2. Barra de filtros de la línea de tiempo
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.timeline_rounded, size: 15, color: cs.primary),
                const SizedBox(width: 5),
                Text(
                  'HISTORIAL DE CAMBIOS (${filteredEntries.length}/${history.entries.length})',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            if (selectedParticipant != null)
              InputChip(
                key: const ValueKey('wi_history_active_person_chip'),
                avatar: _AuthorAvatar(
                  name: selectedParticipant.displayName,
                  radius: 9,
                ),
                label: Text(
                  selectedParticipant.displayName,
                  style: const TextStyle(fontSize: 11),
                ),
                deleteIcon: const Icon(Icons.close_rounded, size: 13),
                onDeleted: () => setState(() => _historyPersonFilter = null),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            FilterChip(
              key: const ValueKey('wi_history_important_only_chip'),
              label: Text(
                _historyImportantOnly
                    ? 'Solo cambios clave'
                    : 'Todos los campos',
                style: const TextStyle(fontSize: 11),
              ),
              selected: _historyImportantOnly,
              onSelected: (v) => setState(() => _historyImportantOnly = v),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ],
        ),

        const SizedBox(height: 10),

        // 3. Línea de tiempo de revisiones
        if (filteredEntries.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: isDark
                  ? cs.surfaceContainerLow
                  : cs.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: 0.35),
              ),
            ),
            child: Text(
              _historyPersonFilter != null
                  ? 'No hay cambios registrados para esta persona con el filtro actual.'
                  : 'No hay eventos en el historial con el filtro actual.',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          )
        else
          for (final entry in filteredEntries)
            _buildHistoryEntryCard(cs: cs, isDark: isDark, entry: entry),
      ],
    );
  }

  Widget _buildParticipantCard({
    required ColorScheme cs,
    required bool isDark,
    required AzureDevOpsWorkItemParticipant participant,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      key: ValueKey('wi_history_participant_${participant.identityKey}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? cs.primary.withValues(alpha: isDark ? 0.22 : 0.12)
              : (isDark
                    ? cs.surfaceContainerHighest.withValues(alpha: 0.38)
                    : cs.surface),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? cs.primary
                : cs.outlineVariant.withValues(alpha: 0.45),
            width: selected ? 1.3 : 0.9,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _AuthorAvatar(name: participant.displayName, radius: 14),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          participant.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${participant.eventCount}',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: cs.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (participant.email != null &&
                      participant.email!.isNotEmpty &&
                      participant.email != participant.displayName)
                    Text(
                      participant.email!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  if (participant.roles.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        for (final role in participant.roles)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: cs.secondaryContainer.withValues(
                                alpha: isDark ? 0.45 : 0.7,
                              ),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              role,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                color: cs.onSecondaryContainer,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryEntryCard({
    required ColorScheme cs,
    required bool isDark,
    required AzureDevOpsWorkItemHistoryEntry entry,
  }) {
    final visibleChanges = _historyImportantOnly
        ? entry.changes.where((c) => c.isImportant).toList()
        : entry.changes;
    final cleanChanges = visibleChanges
        .where((c) => c.fieldReferenceName.toLowerCase() != 'system.history')
        .toList();

    return Container(
      key: ValueKey('wi_history_entry_rev_${entry.rev}'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: isDark ? cs.surfaceContainerLow : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _AuthorAvatar(name: entry.actorLabel, radius: 12),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.actorLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    if (entry.revisedDate != null)
                      Tooltip(
                        message: _formatFullDate(entry.revisedDate),
                        child: Text(
                          _formatDateLabel(entry.revisedDate),
                          style: TextStyle(
                            fontSize: 10.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: isDark ? 0.18 : 0.10),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  entry.rev == 1 ? 'Rev #1 · Creación' : 'Rev #${entry.rev}',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: cs.primary,
                  ),
                ),
              ),
            ],
          ),
          if (cleanChanges.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final change in cleanChanges)
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: _buildFieldChangeRow(cs, isDark, change),
              ),
          ],
          if (entry.relationsAdded.isNotEmpty ||
              entry.relationsRemoved.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final rel in entry.relationsAdded)
                  _buildRelationChangeChip(
                    label: '+ $rel',
                    color: Colors.green,
                    isDark: isDark,
                  ),
                for (final rel in entry.relationsRemoved)
                  _buildRelationChangeChip(
                    label: '- $rel',
                    color: Colors.redAccent,
                    isDark: isDark,
                  ),
              ],
            ),
          ],
          if (entry.comment != null && entry.comment!.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: isDark
                    ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
                    : cs.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(7),
              ),
              child: DevOpsMarkdownView(data: entry.comment!, fontSize: 11.5),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFieldChangeRow(
    ColorScheme cs,
    bool isDark,
    AzureDevOpsWorkItemFieldChange change,
  ) {
    final isState =
        change.fieldReferenceName.trim().toLowerCase() == 'system.state';
    final oldVal = _summarizeHistoryValue(change.oldValue);
    final newVal = _summarizeHistoryValue(change.newValue);

    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          '${change.displayName}:',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: cs.onSurfaceVariant,
          ),
        ),
        if (isState) ...[
          if (oldVal != null) ...[
            _StateChip(state: oldVal),
            Icon(
              Icons.arrow_forward_rounded,
              size: 13,
              color: cs.onSurfaceVariant,
            ),
          ],
          if (newVal != null) _StateChip(state: newVal),
        ] else ...[
          if (oldVal != null) ...[
            Text(
              oldVal,
              style: TextStyle(
                fontSize: 11.5,
                color: cs.onSurfaceVariant,
                decoration: TextDecoration.lineThrough,
              ),
            ),
            Icon(
              Icons.arrow_forward_rounded,
              size: 13,
              color: cs.onSurfaceVariant,
            ),
          ],
          Text(
            newVal ?? '(vacío)',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildRelationChangeChip({
    required String label,
    required Color color,
    required bool isDark,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.18 : 0.10),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  String? _summarizeHistoryValue(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final stripped = raw
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (stripped.isEmpty) return null;
    if (stripped.length <= 140) return stripped;
    return '${stripped.substring(0, 137)}…';
  }
}

({IconData icon, Color color}) _workItemTypeVisual(String type) {
  final lower = type.toLowerCase();
  if (lower.contains('bug') ||
      lower.contains('error') ||
      lower.contains('defecto')) {
    return (icon: Icons.bug_report_rounded, color: Colors.redAccent);
  }
  if (lower.contains('task') || lower.contains('tarea')) {
    return (icon: Icons.task_alt_rounded, color: const Color(0xFFE09F1F));
  }
  if (lower.contains('feature') || lower.contains('epic')) {
    return (icon: Icons.auto_awesome_rounded, color: Colors.purpleAccent);
  }
  return (icon: Icons.bookmark_rounded, color: const Color(0xFF0078D4));
}

({IconData icon, Color color}) _pipelineStatusVisual(String raw) {
  final lower = raw.toLowerCase();
  if (lower.contains('succeed') ||
      lower.contains('complet') ||
      lower.contains('passed')) {
    return (icon: Icons.check_circle_rounded, color: Colors.green);
  }
  if (lower.contains('fail') ||
      lower.contains('reject') ||
      lower.contains('cancel') ||
      lower.contains('error')) {
    return (icon: Icons.cancel_rounded, color: Colors.redAccent);
  }
  if (lower.contains('progress') ||
      lower.contains('running') ||
      lower.contains('queue')) {
    return (icon: Icons.timelapse_rounded, color: const Color(0xFF0078D4));
  }
  if (lower.contains('partial') || lower.contains('warn')) {
    return (icon: Icons.warning_amber_rounded, color: Colors.orange);
  }
  return (icon: Icons.radio_button_unchecked_rounded, color: Colors.grey);
}

class _StateChip extends StatelessWidget {
  final String state;
  const _StateChip({required this.state});

  @override
  Widget build(BuildContext context) {
    final lower = state.toLowerCase();
    final Color color;
    final IconData icon;
    if (lower.contains('hecho') ||
        lower.contains('cerrad') ||
        lower.contains('complet') ||
        lower.contains('done') ||
        lower.contains('closed')) {
      color = Colors.green;
      icon = Icons.check_circle_rounded;
    } else if (lower.contains('curso') ||
        lower.contains('progreso') ||
        lower.contains('activo') ||
        lower.contains('active') ||
        lower.contains('doing')) {
      color = const Color(0xFF0078D4);
      icon = Icons.play_circle_filled_rounded;
    } else if (lower.contains('bloque') ||
        lower.contains('rechaz') ||
        lower.contains('removed')) {
      color = Colors.redAccent;
      icon = Icons.block_rounded;
    } else {
      color = Colors.amber.shade700;
      icon = Icons.radio_button_checked_rounded;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.4), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11.5, color: color),
          const SizedBox(width: 4),
          Text(
            state.isEmpty ? 'Sin estado' : state,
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

class _AuthorAvatar extends StatelessWidget {
  final String name;
  final double radius;
  final bool muted;

  const _AuthorAvatar({
    required this.name,
    this.radius = 12,
    this.muted = false,
  });

  static const _palette = <Color>[
    Color(0xFF0078D4),
    Color(0xFF2E7D32),
    Color(0xFF6A1B9A),
    Color(0xFFD84315),
    Color(0xFF00838F),
    Color(0xFFC2185B),
    Color(0xFF4527A0),
    Color(0xFF1565C0),
  ];

  String _initials(String raw) {
    final parts = raw
        .trim()
        .split(RegExp(r'[\s._@-]+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1))
        .toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = muted
        ? cs.surfaceContainerHighest
        : _palette[name.hashCode.abs() % _palette.length];
    return CircleAvatar(
      radius: radius,
      backgroundColor: bg,
      child: Text(
        _initials(name),
        style: TextStyle(
          fontSize: radius * 0.78,
          fontWeight: FontWeight.w700,
          color: muted ? cs.onSurfaceVariant : Colors.white,
        ),
      ),
    );
  }
}

class _PriorityPill extends StatelessWidget {
  final int priority;
  const _PriorityPill({required this.priority});

  @override
  Widget build(BuildContext context) {
    final color = switch (priority) {
      1 => Colors.redAccent,
      2 => Colors.orange,
      3 => const Color(0xFF0078D4),
      _ => Colors.grey,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.4), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.flag_rounded, size: 11.5, color: color),
          const SizedBox(width: 3),
          Text(
            'P$priority',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final String? tooltip;

  const _MetaTile({
    required this.icon,
    required this.label,
    required this.value,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final content = SizedBox(
      width: 192,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 13.5, color: cs.onSurfaceVariant),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.55,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 1),
                SelectableText(
                  value,
                  style: TextStyle(
                    fontSize: 11.8,
                    fontWeight: FontWeight.w500,
                    color: cs.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    if (tooltip != null && tooltip!.isNotEmpty) {
      return Tooltip(message: tooltip!, child: content);
    }
    return content;
  }
}

class _SectionHeaderLabel extends StatelessWidget {
  final IconData icon;
  final String title;

  const _SectionHeaderLabel({required this.icon, required this.title});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 15, color: cs.primary),
        const SizedBox(width: 6),
        Text(
          title,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
            color: cs.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

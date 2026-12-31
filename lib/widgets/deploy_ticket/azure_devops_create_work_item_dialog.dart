import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/azure_devops_models.dart';
import '../../services/azure_devops_auth_service.dart';
import '../../services/azure_devops_create_wi_draft_service.dart';
import '../../services/azure_devops_service.dart';
import '../../services/clipboard_image_service.dart';
import '../app_toast.dart';
import '../floating_window.dart' show showFloatingWindowResult;
import 'azure_devops_auth_dialog.dart';
import 'azure_devops_quick_action_dialogs.dart'
    show QuickActionFloatingWindowShell;
import 'devops_markdown_editor.dart';
import 'devops_markdown_view.dart';
import 'devops_mention_utils.dart';
import 'devops_project_selector.dart';

/// Abre una ventana flotante guiada (wizard de 5 pasos) para crear un nuevo
/// Work Item en Azure DevOps directamente desde la vista de Tickets Candidatos.
Future<AzureDevOpsCreateWorkItemResult?> showAzureDevOpsCreateWorkItemDialog(
  BuildContext context, {
  String? initialProject,
  List<AzureDevOpsProjectOption>? availableProjects,
  String? initialWorkItemType,
  String? initialAssignedTo,
  String? initialIterationPath,
  String? initialAreaPath,
  String? initialTag,
  List<String> availableWorkItemTypes = const [
    'Product Backlog Item',
    'Solicitud Mesa Ayuda',
    'Bug',
    'Impediment',
    'Task',
  ],
}) {
  return showFloatingWindowResult<AzureDevOpsCreateWorkItemResult>(
    context,
    (ctx, close) => _AzureDevOpsCreateWorkItemDialog(
      initialProject: initialProject,
      availableProjects: availableProjects,
      initialWorkItemType: initialWorkItemType,
      initialAssignedTo: initialAssignedTo,
      initialIterationPath: initialIterationPath,
      initialAreaPath: initialAreaPath,
      initialTag: initialTag,
      availableWorkItemTypes: availableWorkItemTypes,
      onClose: close,
    ),
  );
}

class _WizardStepMeta {
  final String shortTitle;
  final String subtitle;
  final IconData icon;

  const _WizardStepMeta({
    required this.shortTitle,
    required this.subtitle,
    required this.icon,
  });
}

class _DraftInlineImage {
  final String uri;
  final String fileName;
  final Uint8List bytes;

  const _DraftInlineImage({
    required this.uri,
    required this.fileName,
    required this.bytes,
  });
}

class _PendingAttachment {
  final String id;
  final String fileName;
  final Uint8List bytes;
  final TextEditingController commentController;

  _PendingAttachment({
    required this.id,
    required this.fileName,
    required this.bytes,
    String initialComment = '',
  }) : commentController = TextEditingController(text: initialComment);

  int get sizeBytes => bytes.length;

  void dispose() => commentController.dispose();
}

class _CustomFieldRow {
  final String id;
  final TextEditingController keyController;
  final TextEditingController valueController;

  _CustomFieldRow({required this.id, String key = '', String value = ''})
    : keyController = TextEditingController(text: key),
      valueController = TextEditingController(text: value);

  void dispose() {
    keyController.dispose();
    valueController.dispose();
  }
}

class _DescriptionTemplate {
  final String label;
  final IconData icon;
  final String markdown;

  const _DescriptionTemplate({
    required this.label,
    required this.icon,
    required this.markdown,
  });
}

class _AzureDevOpsCreateWorkItemDialog extends StatefulWidget {
  final String? initialProject;
  final List<AzureDevOpsProjectOption>? availableProjects;
  final String? initialWorkItemType;
  final String? initialAssignedTo;
  final String? initialIterationPath;
  final String? initialAreaPath;
  final String? initialTag;
  final List<String> availableWorkItemTypes;
  final void Function([AzureDevOpsCreateWorkItemResult? result]) onClose;

  const _AzureDevOpsCreateWorkItemDialog({
    this.initialProject,
    this.availableProjects,
    this.initialWorkItemType,
    this.initialAssignedTo,
    this.initialIterationPath,
    this.initialAreaPath,
    this.initialTag,
    required this.availableWorkItemTypes,
    required this.onClose,
  });

  @override
  State<_AzureDevOpsCreateWorkItemDialog> createState() =>
      _AzureDevOpsCreateWorkItemDialogState();
}

class _AzureDevOpsCreateWorkItemDialogState
    extends State<_AzureDevOpsCreateWorkItemDialog> {
  static const List<_WizardStepMeta> _steps = [
    _WizardStepMeta(
      shortTitle: 'Identificación',
      subtitle: 'Tipo, título y estado inicial',
      icon: Icons.badge_outlined,
    ),
    _WizardStepMeta(
      shortTitle: 'Descripción',
      subtitle: 'Detalle Markdown, imágenes y padre',
      icon: Icons.description_outlined,
    ),
    _WizardStepMeta(
      shortTitle: 'Clasificación',
      subtitle: 'Asignado, prioridad y rutas',
      icon: Icons.tune_rounded,
    ),
    _WizardStepMeta(
      shortTitle: 'Adjuntos',
      subtitle: 'Archivos opcionales del Work Item',
      icon: Icons.attach_file_rounded,
    ),
    _WizardStepMeta(
      shortTitle: 'Confirmación',
      subtitle: 'Avanzado, resumen y creación',
      icon: Icons.rocket_launch_outlined,
    ),
  ];

  static const String _draftImageScheme = 'draft-image://';
  static final RegExp _draftImageUriRegex = RegExp(
    r'draft-image://[A-Za-z0-9_\-]+',
  );

  static const List<({int value, String label, Color color})> _priorityOptions =
      [
        (value: 1, label: '1 · Crítica', color: Colors.red),
        (value: 2, label: '2 · Alta', color: Colors.deepOrange),
        (value: 3, label: '3 · Media', color: Colors.amber),
        (value: 4, label: '4 · Baja', color: Colors.blueGrey),
      ];

  int _currentStep = 0;
  int _stepDirection = 1;
  bool _showDescriptionPreviewInSummary = false;

  // Paso 1
  String _selectedProject = 'SirWeb';
  List<AzureDevOpsProjectOption> _availableProjects = const [];
  bool _loadingProjects = false;
  late List<AzureDevOpsWorkItemTypeOption> _workItemTypes;
  late String _selectedWorkItemType;
  bool _loadingTypes = false;
  bool _typesLoadedFromServer = false;
  int _projectEpoch = 0;
  int _statesEpoch = 0;
  int _metadataEpoch = 0;
  AzureDevOpsWorkItemTypeMetadata? _currentTypeMetadata;
  bool _priorityClearedByUser = false;
  final TextEditingController _titleCtrl = TextEditingController();
  String? _selectedInitialState;
  List<AzureDevOpsWorkItemStateOption> _availableStates = const [];
  bool _loadingStates = false;
  String? _step1Error;

  // Paso 2
  final TextEditingController _descriptionCtrl = TextEditingController();
  final TextEditingController _parentIdCtrl = TextEditingController();
  String? _step2Error;
  Timer? _parentLookupDebounce;
  int _parentLookupEpoch = 0;
  bool _loadingParentPreview = false;
  int? _loadedParentPreviewId;
  AzureDevOpsWorkItemDetail? _parentPreview;
  String? _parentPreviewError;

  // Paso 3 (Clasificación)
  final TextEditingController _assignedToCtrl = TextEditingController();
  final TextEditingController _tagsCtrl = TextEditingController();
  final TextEditingController _iterationCtrl = TextEditingController();
  final TextEditingController _areaCtrl = TextEditingController();
  int? _selectedPriority = 2;
  List<String> _recentAssignedTo = const [];
  List<String> _recentTags = const [];
  List<String> _recentIterations = const [];
  List<String> _recentAreas = const [];

  // Paso 4 (Adjuntos) e imágenes inline en borrador
  final Map<String, _DraftInlineImage> _draftInlineImages = {};
  int _draftImageSeq = 0;
  final List<_PendingAttachment> _pendingAttachments = [];
  int _attachmentSeq = 0;
  bool _draggingAttachments = false;

  // Paso 5 (Confirmación)
  final TextEditingController _customFieldsCtrl = TextEditingController();
  final TextEditingController _comentarioCtrl = TextEditingController();
  final DevOpsMentionTracker _commentMentionTracker = DevOpsMentionTracker();
  bool _customFieldsVisualMode = false;

  List<AzureDevOpsIdentity> get _localMentionSuggestions {
    final extras = <AzureDevOpsIdentity>[];
    final assigned = _assignedToCtrl.text.trim();
    if (assigned.isNotEmpty) {
      extras.add(
        AzureDevOpsIdentity(
          displayName: assigned,
          uniqueName: assigned.contains('@') ? assigned : null,
        ),
      );
    }
    for (final recent in _recentAssignedTo) {
      final clean = recent.trim();
      if (clean.isEmpty) continue;
      extras.add(
        AzureDevOpsIdentity(
          displayName: clean,
          uniqueName: clean.contains('@') ? clean : null,
        ),
      );
    }
    return buildLocalMentionsFromWorkItem(
      summary: _parentPreview?.summary,
      comments: _parentPreview?.comments ?? const [],
      extra: extras,
    );
  }

  Future<List<AzureDevOpsIdentity>> _searchMentions(String query) {
    return AzureDevOpsService.instance.searchMentionIdentities(
      query: query,
      project: _effectiveProject,
    );
  }

  final List<_CustomFieldRow> _customFieldRows = [];
  int _customFieldRowSeq = 0;
  bool _syncingCustomFields = false;
  bool _notificarInvolucrados = true;
  bool _createLocalTicket = false;
  String? _customFieldsError;
  String? _submitError;
  String? _submitProgressText;
  bool _submitting = false;

  final FocusNode _titleFocusNode = FocusNode();
  final FocusNode _parentFocusNode = FocusNode();
  final FocusNode _customFieldsFocusNode = FocusNode();

  final MenuController _typeMenuController = MenuController();
  final MenuController _stateMenuController = MenuController();

  // Persistencia automática de borrador
  Timer? _draftSaveDebounce;
  bool _draftRestored = false;
  DateTime? _draftRestoredAt;
  final ValueNotifier<DateTime?> _lastAutoSavedAt = ValueNotifier<DateTime?>(
    null,
  );
  int _draftMissingBinaries = 0;
  bool _restoringDraft = false;
  bool _suppressDraftSaveOnDispose = false;
  bool _hasUserModifiedFields = false;

  static const String _prefRecentHistoryPrefix = 'create_wi_recent_history_v1_';

  @override
  void initState() {
    super.initState();
    _applyInitialWidgetValues();
    _attachDraftListeners();
    unawaited(_loadRecentHistoryForProject(_selectedProject));
    unawaited(_bootstrapDraftAndCatalogs());
  }

  void _applyInitialWidgetValues() {
    _currentStep = 0;
    _selectedProject =
        (widget.initialProject != null &&
            widget.initialProject!.trim().isNotEmpty)
        ? widget.initialProject!.trim()
        : 'SirWeb';

    _workItemTypes = _buildFallbackTypes();
    final initialType = widget.initialWorkItemType?.trim() ?? '';
    if (initialType.isNotEmpty) {
      final match = _workItemTypes.firstWhere(
        (t) => t.name.toLowerCase() == initialType.toLowerCase(),
        orElse: () => const AzureDevOpsWorkItemTypeOption(name: ''),
      );
      if (match.name.isNotEmpty) {
        _selectedWorkItemType = match.name;
      } else {
        _workItemTypes = [
          AzureDevOpsWorkItemTypeOption(name: initialType),
          ..._workItemTypes,
        ];
        _selectedWorkItemType = initialType;
      }
    } else {
      _selectedWorkItemType = _workItemTypes.first.name;
    }

    if (widget.availableProjects != null &&
        widget.availableProjects!.isNotEmpty) {
      _availableProjects = List<AzureDevOpsProjectOption>.from(
        widget.availableProjects!,
      );
    }

    _titleCtrl.clear();
    _selectedInitialState = null;
    _step1Error = null;
    _descriptionCtrl.clear();
    _parentIdCtrl.clear();
    _step2Error = null;

    _assignedToCtrl.text = widget.initialAssignedTo?.trim() ?? '';
    _iterationCtrl.text = widget.initialIterationPath?.trim() ?? '';
    _areaCtrl.text = widget.initialAreaPath?.trim() ?? '';
    _tagsCtrl.text = widget.initialTag?.trim() ?? '';
    _selectedPriority = 2;

    _draftInlineImages.clear();
    _draftImageSeq = 0;
    for (final att in _pendingAttachments) {
      att.dispose();
    }
    _pendingAttachments.clear();
    _attachmentSeq = 0;

    _customFieldsCtrl.clear();
    _comentarioCtrl.clear();
    _notificarInvolucrados = true;
    _createLocalTicket = false;
    _customFieldsError = null;
    _submitError = null;
  }

  void _attachDraftListeners() {
    for (final ctrl in [
      _titleCtrl,
      _descriptionCtrl,
      _parentIdCtrl,
      _assignedToCtrl,
      _tagsCtrl,
      _iterationCtrl,
      _areaCtrl,
      _customFieldsCtrl,
      _comentarioCtrl,
    ]) {
      ctrl.addListener(_onDraftTextChanged);
    }
  }

  void _onDraftTextChanged() {
    if (_restoringDraft || _submitting) return;
    _hasUserModifiedFields = true;
    _scheduleDraftSave();
  }

  Future<void> _bootstrapDraftAndCatalogs() async {
    await _restoreDraftIfAny();
    if (!mounted) return;
    await _initCatalogs();
  }

  Future<void> _restoreDraftIfAny() async {
    final draft = await AzureDevOpsCreateWorkItemDraftService.instance.load();
    if (!mounted || draft == null) return;

    _restoringDraft = true;
    try {
      setState(() {
        _currentStep = draft.currentStep.clamp(0, _steps.length - 1);
        if (draft.project.trim().isNotEmpty) {
          _selectedProject = draft.project.trim();
        }
        if (draft.workItemType.trim().isNotEmpty) {
          _selectedWorkItemType = draft.workItemType.trim();
          final exists = _workItemTypes.any(
            (t) => t.name.toLowerCase() == _selectedWorkItemType.toLowerCase(),
          );
          if (!exists) {
            _workItemTypes = [
              AzureDevOpsWorkItemTypeOption(name: _selectedWorkItemType),
              ..._workItemTypes,
            ];
          }
        }
        _titleCtrl.text = draft.title;
        _selectedInitialState = draft.initialState;
        _descriptionCtrl.text = draft.description;
        _parentIdCtrl.text = draft.parentId;
        _assignedToCtrl.text = draft.assignedTo;
        _selectedPriority = draft.priority;
        _tagsCtrl.text = draft.tags;
        _iterationCtrl.text = draft.iterationPath;
        _areaCtrl.text = draft.areaPath;

        _draftInlineImages.clear();
        for (final entry in draft.inlineImages) {
          final bytes = draft.inlineImageBytes[entry.uri];
          if (bytes != null && bytes.isNotEmpty) {
            _draftInlineImages[entry.uri] = _DraftInlineImage(
              uri: entry.uri,
              fileName: entry.fileName,
              bytes: bytes,
            );
          }
        }
        _draftImageSeq = draft.draftImageSeq;

        for (final att in _pendingAttachments) {
          att.dispose();
        }
        _pendingAttachments.clear();
        for (final entry in draft.attachments) {
          final bytes = draft.attachmentBytes[entry.id];
          if (bytes != null && bytes.isNotEmpty) {
            final att = _PendingAttachment(
              id: entry.id,
              fileName: entry.fileName,
              bytes: bytes,
              initialComment: entry.comment,
            );
            att.commentController.addListener(_onDraftTextChanged);
            _pendingAttachments.add(att);
          }
        }
        _attachmentSeq = draft.attachmentSeq;

        _customFieldsCtrl.text = draft.customFieldsJson;
        _comentarioCtrl.text = draft.comentario;
        _notificarInvolucrados = draft.notificarInvolucrados;
        _createLocalTicket = draft.createLocalTicket;

        _hasUserModifiedFields = true;
        _draftRestored = true;
        _draftRestoredAt = draft.savedAt;
        _draftMissingBinaries = draft.missingBinaryCount;
      });
    } finally {
      _restoringDraft = false;
    }
  }

  ({
    AzureDevOpsCreateWorkItemDraft draft,
    Map<String, Uint8List> inlineBytes,
    Map<String, Uint8List> attachmentBytes,
  })
  _buildDraftSnapshot() {
    final inlineEntries = <DraftInlineImageEntry>[];
    final inlineBytes = <String, Uint8List>{};
    for (final img in _draftInlineImages.values) {
      final storageName =
          AzureDevOpsCreateWorkItemDraftService.buildStorageFileName(
            'inline',
            img.uri.replaceFirst(_draftImageScheme, ''),
            img.fileName,
          );
      inlineEntries.add(
        DraftInlineImageEntry(
          uri: img.uri,
          fileName: img.fileName,
          storageFileName: storageName,
        ),
      );
      inlineBytes[img.uri] = img.bytes;
    }

    final attachmentEntries = <DraftAttachmentEntry>[];
    final attachmentBytes = <String, Uint8List>{};
    for (final att in _pendingAttachments) {
      final storageName =
          AzureDevOpsCreateWorkItemDraftService.buildStorageFileName(
            'att',
            att.id,
            att.fileName,
          );
      attachmentEntries.add(
        DraftAttachmentEntry(
          id: att.id,
          fileName: att.fileName,
          comment: att.commentController.text,
          storageFileName: storageName,
        ),
      );
      attachmentBytes[att.id] = att.bytes;
    }

    final draft = AzureDevOpsCreateWorkItemDraft(
      savedAt: DateTime.now(),
      currentStep: _currentStep,
      project: _selectedProject,
      workItemType: _selectedWorkItemType,
      title: _titleCtrl.text,
      initialState: _selectedInitialState,
      description: _descriptionCtrl.text,
      parentId: _parentIdCtrl.text,
      assignedTo: _assignedToCtrl.text,
      priority: _selectedPriority,
      tags: _tagsCtrl.text,
      iterationPath: _iterationCtrl.text,
      areaPath: _areaCtrl.text,
      inlineImages: inlineEntries,
      draftImageSeq: _draftImageSeq,
      attachments: attachmentEntries,
      attachmentSeq: _attachmentSeq,
      customFieldsJson: _customFieldsCtrl.text,
      comentario: _comentarioCtrl.text,
      notificarInvolucrados: _notificarInvolucrados,
      createLocalTicket: _createLocalTicket,
    );
    return (
      draft: draft,
      inlineBytes: inlineBytes,
      attachmentBytes: attachmentBytes,
    );
  }

  void _scheduleDraftSave({bool immediate = false}) {
    if (_restoringDraft || _submitting || !_hasUserModifiedFields) return;
    _draftSaveDebounce?.cancel();
    if (immediate) {
      final snap = _buildDraftSnapshot();
      unawaited(
        AzureDevOpsCreateWorkItemDraftService.instance
            .save(
              snap.draft,
              inlineImageBytes: snap.inlineBytes,
              attachmentBytes: snap.attachmentBytes,
            )
            .then((_) {
              if (mounted) {
                _lastAutoSavedAt.value = DateTime.now();
              }
            }),
      );
      return;
    }
    _draftSaveDebounce = Timer(const Duration(milliseconds: 800), () {
      if (!mounted || _submitting || !_hasUserModifiedFields) return;
      final snap = _buildDraftSnapshot();
      unawaited(
        AzureDevOpsCreateWorkItemDraftService.instance
            .save(
              snap.draft,
              inlineImageBytes: snap.inlineBytes,
              attachmentBytes: snap.attachmentBytes,
            )
            .then((_) {
              if (mounted) {
                _lastAutoSavedAt.value = DateTime.now();
              }
            }),
      );
    });
  }

  Future<void> _discardDraft() async {
    _draftSaveDebounce?.cancel();
    _parentLookupDebounce?.cancel();
    _restoringDraft = true;
    try {
      await AzureDevOpsCreateWorkItemDraftService.instance.clear();
      if (!mounted) return;
      final epoch = ++_projectEpoch;
      _statesEpoch++;
      _parentLookupEpoch++;
      for (final r in _customFieldRows) {
        r.dispose();
      }
      _customFieldRows.clear();
      setState(() {
        _applyInitialWidgetValues();
        _hasUserModifiedFields = false;
        _draftRestored = false;
        _draftRestoredAt = null;
        _lastAutoSavedAt.value = null;
        _draftMissingBinaries = 0;
        _availableStates = const [];
        _loadingParentPreview = false;
        _loadedParentPreviewId = null;
        _parentPreview = null;
        _parentPreviewError = null;
        _customFieldsVisualMode = false;
      });
      unawaited(_loadRecentHistoryForProject(_selectedProject));
      await _reloadCatalogsForProject(forceRefresh: false, epoch: epoch);
    } finally {
      _restoringDraft = false;
    }
    if (mounted) {
      AppToast.info('Borrador descartado.');
    }
  }

  // ── Historial local de sugerencias por proyecto ──────────────────────────

  String _recentHistoryPrefKey(String project) {
    final normalized = project.trim().isEmpty
        ? 'default'
        : project.trim().toLowerCase();
    return '$_prefRecentHistoryPrefix$normalized';
  }

  Future<void> _loadRecentHistoryForProject(String project) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_recentHistoryPrefKey(project));
      if (!mounted) return;
      if (raw == null || raw.trim().isEmpty) {
        setState(() {
          _recentAssignedTo = const [];
          _recentTags = const [];
          _recentIterations = const [];
          _recentAreas = const [];
        });
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      List<String> readList(String key) {
        final v = decoded[key];
        if (v is! List) return const [];
        return v
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .take(8)
            .toList();
      }

      setState(() {
        _recentAssignedTo = readList('assignedTo');
        _recentTags = readList('tags');
        _recentIterations = readList('iterations');
        _recentAreas = readList('areas');
      });
    } catch (_) {
      // Ignorar errores de lectura de preferencias locales.
    }
  }

  Future<void> _saveRecentHistoryForProject() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = _recentHistoryPrefKey(_selectedProject);
      List<String> merge(List<String> existing, Iterable<String> additions) {
        final result = <String>[];
        final seen = <String>{};
        for (final item in [...additions, ...existing]) {
          final clean = item.trim();
          if (clean.isEmpty) continue;
          if (seen.add(clean.toLowerCase())) {
            result.add(clean);
            if (result.length >= 8) break;
          }
        }
        return result;
      }

      final assigned = _assignedToCtrl.text.trim();
      final iteration = _iterationCtrl.text.trim();
      final area = _areaCtrl.text.trim();
      final tags = _parseTags();

      final payload = <String, List<String>>{
        'assignedTo': merge(_recentAssignedTo, [
          if (assigned.isNotEmpty) assigned,
        ]),
        'tags': merge(_recentTags, tags),
        'iterations': merge(_recentIterations, [
          if (iteration.isNotEmpty) iteration,
        ]),
        'areas': merge(_recentAreas, [if (area.isNotEmpty) area]),
      };
      await prefs.setString(key, jsonEncode(payload));
    } catch (_) {
      // No bloquear el cierre por un fallo de SharedPreferences.
    }
  }

  // ── Plantillas rápidas de descripción por tipo ───────────────────────────

  List<_DescriptionTemplate> _templatesForCurrentType() {
    final lower = _effectiveWorkItemType.toLowerCase();
    if (lower.contains('bug')) {
      return const [
        _DescriptionTemplate(
          label: 'Reporte de Bug',
          icon: Icons.bug_report_outlined,
          markdown:
              '### Pasos para reproducir\n1. \n2. \n\n### Resultado actual\n\n### Resultado esperado\n\n### Ambiente / Evidencia\n- Ambiente: ',
        ),
        _DescriptionTemplate(
          label: 'Análisis técnico',
          icon: Icons.code_rounded,
          markdown:
              '### Causa raíz\n\n### Solución propuesta\n\n### Impacto / Regresión\n',
        ),
      ];
    }
    if (lower.contains('solicitud') || lower.contains('mesa')) {
      return const [
        _DescriptionTemplate(
          label: 'Solicitud de soporte',
          icon: Icons.support_agent_rounded,
          markdown:
              '### Solicitante / Área\n- \n\n### Detalle del requerimiento\n\n### Impacto operativo\n\n### Criterios de cierre\n- [ ] ',
        ),
        _DescriptionTemplate(
          label: 'Checklist de atención',
          icon: Icons.checklist_rounded,
          markdown:
              '### Validaciones previas\n- [ ] Respaldo / evidencia\n- [ ] Validado en QA\n- [ ] Aprobación del solicitante\n',
        ),
      ];
    }
    if (lower.contains('task') || lower.contains('tarea')) {
      return const [
        _DescriptionTemplate(
          label: 'Tarea técnica',
          icon: Icons.task_alt_rounded,
          markdown:
              '### Objetivo\n\n### Pasos de ejecución\n- [ ] \n- [ ] \n\n### Validación\n',
        ),
      ];
    }
    return const [
      _DescriptionTemplate(
        label: 'Historia / PBI',
        icon: Icons.bookmark_border_rounded,
        markdown:
            '### Contexto / Objetivo\n\n### Alcance funcional\n- \n\n### Criterios de aceptación\n- [ ] \n- [ ] \n',
      ),
      _DescriptionTemplate(
        label: 'Checklist técnico',
        icon: Icons.checklist_rounded,
        markdown:
            '### Notas técnicas\n\n### Validaciones\n- [ ] Pruebas unitarias / QA\n- [ ] Documentación actualizada\n',
      ),
    ];
  }

  void _applyDescriptionTemplate(_DescriptionTemplate template) {
    final current = _descriptionCtrl.text.trim();
    final nextText = current.isEmpty
        ? template.markdown
        : '$current\n\n${template.markdown}';
    _descriptionCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
    _hasUserModifiedFields = true;
    _scheduleDraftSave();
    setState(() {});
  }

  // ── Validación y vista previa en vivo del Work Item padre ────────────────

  void _scheduleParentLookup({bool immediate = false}) {
    _parentLookupDebounce?.cancel();
    final parsed = _parseParentId();
    if (parsed == null || parsed < 0) {
      _parentLookupEpoch++;
      if (_loadingParentPreview ||
          _parentPreview != null ||
          _parentPreviewError != null ||
          _loadedParentPreviewId != null) {
        setState(() {
          _loadingParentPreview = false;
          _loadedParentPreviewId = null;
          _parentPreview = null;
          _parentPreviewError = null;
        });
      }
      return;
    }
    if (immediate) {
      unawaited(_fetchParentPreview(parsed));
      return;
    }
    _parentLookupDebounce = Timer(const Duration(milliseconds: 550), () {
      if (!mounted) return;
      final latest = _parseParentId();
      if (latest == parsed && latest != null && latest > 0) {
        unawaited(_fetchParentPreview(latest));
      }
    });
  }

  Future<void> _fetchParentPreview(int workItemId) async {
    final epoch = ++_parentLookupEpoch;
    setState(() {
      _loadingParentPreview = true;
      _parentPreviewError = null;
      if (_loadedParentPreviewId != workItemId) {
        _parentPreview = null;
      }
    });
    try {
      final detail = await AzureDevOpsService.instance.getWorkItemDetail(
        workItemId,
      );
      if (!mounted || epoch != _parentLookupEpoch) return;
      setState(() {
        _loadingParentPreview = false;
        _loadedParentPreviewId = workItemId;
        _parentPreview = detail;
        _parentPreviewError = null;
      });
    } catch (e) {
      if (!mounted || epoch != _parentLookupEpoch) return;
      final clean = e.toString().replaceFirst('Exception: ', '');
      setState(() {
        _loadingParentPreview = false;
        _loadedParentPreviewId = workItemId;
        _parentPreview = null;
        _parentPreviewError = clean.isEmpty
            ? 'No se encontró el Work Item #$workItemId.'
            : clean;
      });
    }
  }

  // ── Editor visual Clave-Valor para campos personalizados JSON ────────────

  void _populateCustomFieldRowsFromJson() {
    for (final r in _customFieldRows) {
      r.dispose();
    }
    _customFieldRows.clear();
    final parsed = _parseCustomFields(updateError: true);
    if (parsed != null && parsed.isNotEmpty) {
      for (final entry in parsed.entries) {
        final valStr = entry.value is String
            ? entry.value as String
            : jsonEncode(entry.value);
        _customFieldRows.add(
          _CustomFieldRow(
            id: 'cf_${++_customFieldRowSeq}',
            key: entry.key,
            value: valStr,
          ),
        );
      }
    }
    if (_customFieldRows.isEmpty) {
      _customFieldRows.add(_CustomFieldRow(id: 'cf_${++_customFieldRowSeq}'));
    }
  }

  void _syncJsonFromCustomFieldRows() {
    if (_syncingCustomFields) return;
    _syncingCustomFields = true;
    try {
      final map = <String, dynamic>{};
      for (final row in _customFieldRows) {
        final k = row.keyController.text.trim();
        if (k.isEmpty) continue;
        final rawVal = row.valueController.text.trim();
        dynamic parsedVal = rawVal;
        if (rawVal == 'true') {
          parsedVal = true;
        } else if (rawVal == 'false') {
          parsedVal = false;
        } else if (rawVal == 'null') {
          parsedVal = null;
        } else if (rawVal.isNotEmpty && num.tryParse(rawVal) != null) {
          parsedVal = num.parse(rawVal);
        } else if ((rawVal.startsWith('{') && rawVal.endsWith('}')) ||
            (rawVal.startsWith('[') && rawVal.endsWith(']'))) {
          try {
            parsedVal = jsonDecode(rawVal);
          } catch (_) {
            parsedVal = rawVal;
          }
        }
        map[k] = parsedVal;
      }
      final nextJson = map.isEmpty
          ? ''
          : const JsonEncoder.withIndent('  ').convert(map);
      if (_customFieldsCtrl.text != nextJson) {
        _customFieldsCtrl.text = nextJson;
      }
      if (_customFieldsError != null) {
        _customFieldsError = null;
      }
      _hasUserModifiedFields = true;
      _scheduleDraftSave();
    } finally {
      _syncingCustomFields = false;
    }
  }

  void _toggleCustomFieldsMode(bool visual) {
    if (visual == _customFieldsVisualMode) return;
    if (visual) {
      if (_customFieldsCtrl.text.trim().isNotEmpty &&
          _parseCustomFields(updateError: true) == null) {
        AppToast.warning(
          'Corrige el JSON inválido antes de cambiar al modo visual.',
        );
        return;
      }
      _populateCustomFieldRowsFromJson();
    } else {
      _syncJsonFromCustomFieldRows();
    }
    setState(() => _customFieldsVisualMode = visual);
  }

  void _addCustomFieldRow() {
    setState(() {
      _customFieldRows.add(_CustomFieldRow(id: 'cf_${++_customFieldRowSeq}'));
    });
  }

  void _removeCustomFieldRow(String id) {
    final idx = _customFieldRows.indexWhere((r) => r.id == id);
    if (idx < 0) return;
    final removed = _customFieldRows.removeAt(idx);
    removed.dispose();
    if (_customFieldRows.isEmpty) {
      _customFieldRows.add(_CustomFieldRow(id: 'cf_${++_customFieldRowSeq}'));
    }
    _syncJsonFromCustomFieldRows();
    setState(() {});
  }

  bool _isImageFileName(String fileName) {
    final lower = fileName.trim().toLowerCase();
    return lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.bmp');
  }

  List<String> _missingReferencedInlineImages() {
    final refs = {
      ..._extractReferencedDraftImageUris(_descriptionCtrl.text),
      ..._extractReferencedDraftImageUris(_comentarioCtrl.text),
      for (final att in _pendingAttachments)
        ..._extractReferencedDraftImageUris(att.commentController.text),
    };
    return refs.where((uri) => !_draftInlineImages.containsKey(uri)).toList();
  }

  void _appendTag(String tag) {
    final clean = tag.trim();
    if (clean.isEmpty) return;
    final existing = _parseTags();
    if (existing.any((t) => t.toLowerCase() == clean.toLowerCase())) return;
    final next = [...existing, clean].join(', ');
    _tagsCtrl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _hasUserModifiedFields = true;
    _scheduleDraftSave();
    setState(() {});
  }

  void _removeTag(String tag) {
    final remaining = _parseTags()
        .where((t) => t.toLowerCase() != tag.toLowerCase())
        .toList();
    final next = remaining.join(', ');
    _tagsCtrl.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _hasUserModifiedFields = true;
    _scheduleDraftSave();
    setState(() {});
  }

  List<AzureDevOpsWorkItemTypeOption> _buildFallbackTypes() {
    final seen = <String>{};
    final result = <AzureDevOpsWorkItemTypeOption>[];
    for (final raw in [
      ...widget.availableWorkItemTypes,
      'Product Backlog Item',
      'Solicitud Mesa Ayuda',
      'Bug',
      'Impediment',
      'Task',
    ]) {
      final clean = raw.trim();
      if (clean.isEmpty) continue;
      if (seen.add(clean.toLowerCase())) {
        result.add(AzureDevOpsWorkItemTypeOption(name: clean));
      }
    }
    return result;
  }

  String? get _effectiveProject {
    final trimmed = _selectedProject.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<void> _initCatalogs() async {
    final epoch = _projectEpoch;
    await Future.wait([
      if (_availableProjects.isEmpty) _loadProjects(),
      _loadWorkItemTypes(epoch: epoch),
    ]);
    if (!mounted || epoch != _projectEpoch) return;
    await Future.wait([
      _loadStatesForCurrentType(projectEpoch: epoch),
      _loadMetadataForCurrentType(projectEpoch: epoch),
    ]);
  }

  Future<void> _loadProjects() async {
    if (mounted) {
      setState(() => _loadingProjects = true);
    }
    try {
      final projects = await AzureDevOpsService.instance.getProjects();
      if (!mounted) return;
      setState(() {
        if (projects.isNotEmpty) {
          _availableProjects = projects;
        }
        _loadingProjects = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _loadingProjects = false);
      }
    }
  }

  Future<void> _loadWorkItemTypes({
    bool forceRefresh = false,
    int? epoch,
  }) async {
    final targetEpoch = epoch ?? _projectEpoch;
    final targetProject = _effectiveProject;
    if (mounted && targetEpoch == _projectEpoch) {
      setState(() => _loadingTypes = true);
    }
    try {
      final serverTypes = await AzureDevOpsService.instance.getWorkItemTypes(
        project: targetProject,
        forceRefresh: forceRefresh,
      );
      if (!mounted || targetEpoch != _projectEpoch) return;
      if (serverTypes.isNotEmpty) {
        setState(() {
          _workItemTypes = serverTypes;
          _typesLoadedFromServer = true;
          _loadingTypes = false;
          final matched = serverTypes.firstWhere(
            (t) => t.name.toLowerCase() == _selectedWorkItemType.toLowerCase(),
            orElse: () => const AzureDevOpsWorkItemTypeOption(name: ''),
          );
          _selectedWorkItemType = matched.name.isNotEmpty
              ? matched.name
              : serverTypes.first.name;
        });
      } else {
        setState(() {
          if (targetProject != null &&
              targetProject.toLowerCase() != 'sirweb') {
            _workItemTypes = const [];
            _selectedWorkItemType = '';
          }
          _typesLoadedFromServer = false;
          _loadingTypes = false;
        });
      }
    } catch (_) {
      if (!mounted || targetEpoch != _projectEpoch) return;
      setState(() {
        if (targetProject != null && targetProject.toLowerCase() != 'sirweb') {
          _workItemTypes = const [];
          _selectedWorkItemType = '';
        }
        _typesLoadedFromServer = false;
        _loadingTypes = false;
      });
    }
  }

  Future<void> _onProjectChanged(String project) async {
    final clean = project.trim();
    if (clean.isEmpty) return;
    if (clean.toLowerCase() == _selectedProject.trim().toLowerCase()) {
      return;
    }
    if (_typeMenuController.isOpen) _typeMenuController.close();
    if (_stateMenuController.isOpen) _stateMenuController.close();

    final epoch = ++_projectEpoch;
    _statesEpoch++;
    _metadataEpoch++;
    setState(() {
      _selectedProject = clean;
      _workItemTypes = const [];
      _selectedWorkItemType = '';
      _typesLoadedFromServer = false;
      _currentTypeMetadata = null;
      _availableStates = const [];
      _selectedInitialState = null;
      _iterationCtrl.clear();
      _areaCtrl.clear();
      _step1Error = null;
      _loadingTypes = true;
      _loadingStates = true;
    });
    _hasUserModifiedFields = true;
    _scheduleDraftSave(immediate: true);
    unawaited(_loadRecentHistoryForProject(clean));
    await _reloadCatalogsForProject(forceRefresh: true, epoch: epoch);
    if (mounted && epoch == _projectEpoch && _hasUserModifiedFields) {
      _scheduleDraftSave(immediate: true);
    }
  }

  Future<void> _reloadCatalogsForProject({
    bool forceRefresh = false,
    int? epoch,
  }) async {
    final targetEpoch = epoch ?? _projectEpoch;
    await _loadWorkItemTypes(forceRefresh: forceRefresh, epoch: targetEpoch);
    if (!mounted || targetEpoch != _projectEpoch) return;
    await Future.wait([
      _loadStatesForCurrentType(
        forceRefresh: forceRefresh,
        projectEpoch: targetEpoch,
      ),
      _loadMetadataForCurrentType(
        forceRefresh: forceRefresh,
        projectEpoch: targetEpoch,
      ),
    ]);
  }

  @override
  void dispose() {
    _draftSaveDebounce?.cancel();
    _parentLookupDebounce?.cancel();
    if (!_suppressDraftSaveOnDispose && _hasUserModifiedFields) {
      final snap = _buildDraftSnapshot();
      unawaited(
        AzureDevOpsCreateWorkItemDraftService.instance.save(
          snap.draft,
          inlineImageBytes: snap.inlineBytes,
          attachmentBytes: snap.attachmentBytes,
        ),
      );
    }
    _titleCtrl.dispose();
    _descriptionCtrl.dispose();
    _parentIdCtrl.dispose();
    _assignedToCtrl.dispose();
    _tagsCtrl.dispose();
    _iterationCtrl.dispose();
    _areaCtrl.dispose();
    for (final att in _pendingAttachments) {
      att.dispose();
    }
    for (final row in _customFieldRows) {
      row.dispose();
    }
    _customFieldsCtrl.dispose();
    _comentarioCtrl.dispose();
    _titleFocusNode.dispose();
    _parentFocusNode.dispose();
    _customFieldsFocusNode.dispose();
    _lastAutoSavedAt.dispose();
    super.dispose();
  }

  /// Registra una imagen pegada/arrastrada en borrador y devuelve una URI
  /// local (`draft-image://img_N`) que [DevOpsMarkdownView] previsualiza desde
  /// memoria y que `_submit()` sube automáticamente al crear el Work Item.
  Future<String?> _registerDraftInlineImage(
    String fileName,
    Uint8List bytes,
  ) async {
    if (bytes.isEmpty) return null;
    final cleanName = fileName.trim().isEmpty
        ? 'imagen_${_draftImageSeq + 1}.png'
        : fileName.trim();
    final id = 'img_${++_draftImageSeq}';
    final uri = '$_draftImageScheme$id';
    _draftInlineImages[uri] = _DraftInlineImage(
      uri: uri,
      fileName: cleanName,
      bytes: bytes,
    );
    if (mounted) {
      setState(() {});
    }
    _hasUserModifiedFields = true;
    _scheduleDraftSave(immediate: true);
    AppToast.info(
      'Imagen "$cleanName" agregada al borrador. Se subirá al crear el Work Item.',
    );
    return uri;
  }

  Uint8List? _resolveDraftInlineImage(String src) {
    return _draftInlineImages[src.trim()]?.bytes;
  }

  Set<String> _extractReferencedDraftImageUris(String text) {
    if (text.isEmpty) return const {};
    return _draftImageUriRegex
        .allMatches(text)
        .map((m) => m.group(0)!)
        .where(_draftInlineImages.containsKey)
        .toSet();
  }

  String _replaceDraftImageUris(String text, Map<String, String> urlByUri) {
    if (text.isEmpty || urlByUri.isEmpty) return text;
    var updated = text;
    urlByUri.forEach((draftUri, remoteUrl) {
      updated = updated.replaceAll(draftUri, remoteUrl);
    });
    return updated;
  }

  void _addPendingAttachments(
    List<({String fileName, Uint8List bytes})> items,
  ) {
    if (items.isEmpty) return;
    var addedAny = false;
    setState(() {
      for (final item in items) {
        if (item.bytes.isEmpty) continue;
        final cleanName = item.fileName.trim().isEmpty
            ? 'archivo_${_attachmentSeq + 1}'
            : item.fileName.trim();
        final att = _PendingAttachment(
          id: 'att_${++_attachmentSeq}',
          fileName: cleanName,
          bytes: item.bytes,
        );
        att.commentController.addListener(_onDraftTextChanged);
        _pendingAttachments.add(att);
        addedAny = true;
      }
    });
    if (addedAny) {
      _hasUserModifiedFields = true;
      _scheduleDraftSave(immediate: true);
    }
  }

  void _removePendingAttachment(String id) {
    final idx = _pendingAttachments.indexWhere((a) => a.id == id);
    if (idx < 0) return;
    setState(() {
      final removed = _pendingAttachments.removeAt(idx);
      removed.dispose();
    });
    _hasUserModifiedFields = true;
    _scheduleDraftSave(immediate: true);
  }

  Future<void> _pickPendingAttachments() async {
    try {
      final result = await FilePicker.pickFiles(
        dialogTitle: 'Seleccionar archivos para adjuntar al Work Item',
        allowMultiple: true,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;

      final loaded = <({String fileName, Uint8List bytes})>[];
      for (final f in result.files) {
        Uint8List? bytes = f.bytes;
        if (bytes == null && f.path != null && f.path!.isNotEmpty) {
          bytes = await File(f.path!).readAsBytes();
        }
        if (bytes != null && bytes.isNotEmpty) {
          loaded.add((fileName: f.name, bytes: bytes));
        }
      }
      if (!mounted) return;
      if (loaded.isEmpty) {
        AppToast.warning('No se pudieron leer los archivos seleccionados.');
        return;
      }
      _addPendingAttachments(loaded);
    } catch (e) {
      AppToast.error(
        'No se pudieron seleccionar los archivos: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    }
  }

  Future<void> _pasteClipboardImageAsAttachment() async {
    try {
      final clipImg = await ClipboardImageService.readImage();
      if (!mounted) return;
      if (clipImg == null || clipImg.bytes.isEmpty) {
        AppToast.info('No hay ninguna imagen en el portapapeles.');
        return;
      }
      _addPendingAttachments([
        (fileName: clipImg.fileName, bytes: clipImg.bytes),
      ]);
      AppToast.success('Imagen "${clipImg.fileName}" agregada a adjuntos.');
    } on ClipboardImageException catch (e) {
      if (mounted) {
        AppToast.warning(e.message);
      }
    } catch (e) {
      AppToast.error(
        'No se pudo leer la imagen del portapapeles: ${e.toString().replaceFirst('Exception: ', '')}',
      );
    }
  }

  Future<void> _handleDropAttachments(DropDoneDetails details) async {
    if (!mounted) return;
    setState(() => _draggingAttachments = false);
    if (details.files.isEmpty) return;

    final loaded = <({String fileName, Uint8List bytes})>[];
    int failed = 0;
    for (final xfile in details.files) {
      final name = xfile.name.isNotEmpty
          ? xfile.name
          : xfile.path.split(Platform.pathSeparator).last;
      try {
        final bytes = await xfile.readAsBytes();
        if (bytes.isNotEmpty) {
          loaded.add((fileName: name, bytes: bytes));
        } else {
          failed++;
        }
      } catch (_) {
        failed++;
      }
    }
    if (!mounted) return;
    if (loaded.isNotEmpty) {
      _addPendingAttachments(loaded);
    }
    if (failed > 0) {
      AppToast.warning(
        'No se pudieron leer $failed elemento(s) arrastrado(s) (verifica que no sean carpetas vacías).',
      );
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  IconData _attachmentIcon(String fileName) {
    final dot = fileName.lastIndexOf('.');
    final ext = dot >= 0 ? fileName.substring(dot + 1).toLowerCase() : '';
    switch (ext) {
      case 'png':
      case 'jpg':
      case 'jpeg':
      case 'gif':
      case 'webp':
      case 'bmp':
        return Icons.image_outlined;
      case 'pdf':
        return Icons.picture_as_pdf_outlined;
      case 'sql':
      case 'pls':
      case 'pck':
      case 'pkb':
      case 'pks':
        return Icons.storage_outlined;
      case 'json':
      case 'xml':
      case 'yaml':
      case 'yml':
      case 'dart':
      case 'cs':
      case 'js':
      case 'ts':
        return Icons.code_rounded;
      case 'xls':
      case 'xlsx':
      case 'csv':
        return Icons.table_chart_outlined;
      case 'doc':
      case 'docx':
      case 'txt':
      case 'md':
        return Icons.description_outlined;
      case 'zip':
      case 'rar':
      case '7z':
      case 'gz':
        return Icons.folder_zip_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  String get _effectiveWorkItemType => _selectedWorkItemType.trim();

  String _resolveCurrentUserIdentity() {
    final authCtx = AzureDevOpsAuthService.instance.authContext.value;
    final email = authCtx?.email?.trim() ?? '';
    if (email.isNotEmpty) return email;
    final displayName = authCtx?.displayName?.trim() ?? '';
    if (displayName.isNotEmpty) return displayName;
    return AzureDevOpsAuthService.resolveCurrentUser();
  }

  Future<void> _loadStatesForCurrentType({
    bool forceRefresh = false,
    int? projectEpoch,
  }) async {
    final targetProjectEpoch = projectEpoch ?? _projectEpoch;
    final targetStatesEpoch = ++_statesEpoch;
    final targetProject = _effectiveProject;
    final type = _effectiveWorkItemType;
    if (type.isEmpty) {
      if (mounted &&
          targetProjectEpoch == _projectEpoch &&
          targetStatesEpoch == _statesEpoch) {
        setState(() {
          _availableStates = const [];
          _selectedInitialState = null;
          _loadingStates = false;
        });
      }
      return;
    }

    // Si el endpoint `/workitem-types` ya devolvió los estados válidos para
    // este tipo, los usamos directamente evitando un round-trip adicional.
    final embeddedStates = _selectedTypeOption?.states ?? const [];
    if (embeddedStates.isNotEmpty) {
      if (!mounted ||
          targetProjectEpoch != _projectEpoch ||
          targetStatesEpoch != _statesEpoch) {
        return;
      }
      setState(() {
        _availableStates = embeddedStates;
        _loadingStates = false;
        if (_selectedInitialState != null &&
            !embeddedStates.any(
              (s) =>
                  s.name.toLowerCase() == _selectedInitialState!.toLowerCase(),
            )) {
          _selectedInitialState = null;
        }
      });
      return;
    }

    if (mounted &&
        targetProjectEpoch == _projectEpoch &&
        targetStatesEpoch == _statesEpoch) {
      setState(() => _loadingStates = true);
    }
    try {
      final states = await AzureDevOpsService.instance.getWorkItemStates(
        workItemTypes: type,
        project: targetProject,
        forceRefresh: forceRefresh,
      );
      if (!mounted ||
          targetProjectEpoch != _projectEpoch ||
          targetStatesEpoch != _statesEpoch) {
        return;
      }
      setState(() {
        _availableStates = states;
        _loadingStates = false;
        if (_selectedInitialState != null &&
            !states.any(
              (s) =>
                  s.name.toLowerCase() == _selectedInitialState!.toLowerCase(),
            )) {
          _selectedInitialState = null;
        }
      });
    } catch (_) {
      if (!mounted ||
          targetProjectEpoch != _projectEpoch ||
          targetStatesEpoch != _statesEpoch) {
        return;
      }
      setState(() {
        _availableStates = const [];
        _loadingStates = false;
      });
    }
  }

  bool get _supportsPriority => _currentTypeMetadata?.supportsPriority ?? true;

  List<int> get _effectiveAllowedPriorities {
    final meta = _currentTypeMetadata;
    if (meta == null) return const [1, 2, 3, 4];
    return meta.allowedPriorityValues;
  }

  ({int value, String label, Color color}) _priorityVisualForValue(
    int value,
    ColorScheme cs,
  ) {
    for (final opt in _priorityOptions) {
      if (opt.value == value) return opt;
    }
    return (
      value: value,
      label: '$value · Prioridad $value',
      color: cs.primary,
    );
  }

  void _reconcileSelectedPriority() {
    final allowed = _effectiveAllowedPriorities;
    if (!_supportsPriority || allowed.isEmpty) {
      _selectedPriority = null;
      return;
    }
    if (_selectedPriority != null && allowed.contains(_selectedPriority)) {
      return;
    }
    if (_selectedPriority == null && _priorityClearedByUser) {
      return;
    }
    _selectedPriority = allowed.contains(2) ? 2 : allowed.first;
  }

  Future<void> _loadMetadataForCurrentType({
    bool forceRefresh = false,
    int? projectEpoch,
  }) async {
    final targetProjectEpoch = projectEpoch ?? _projectEpoch;
    final targetMetaEpoch = ++_metadataEpoch;
    final targetProject = _effectiveProject;
    final type = _effectiveWorkItemType;
    if (type.isEmpty) {
      if (mounted &&
          targetProjectEpoch == _projectEpoch &&
          targetMetaEpoch == _metadataEpoch) {
        setState(() {
          _currentTypeMetadata = null;
          _reconcileSelectedPriority();
        });
      }
      return;
    }

    try {
      final meta = await AzureDevOpsService.instance.getWorkItemTypeMetadata(
        workItemType: type,
        project: targetProject,
        forceRefresh: forceRefresh,
      );
      if (!mounted ||
          targetProjectEpoch != _projectEpoch ||
          targetMetaEpoch != _metadataEpoch) {
        return;
      }
      setState(() {
        _currentTypeMetadata = meta;
        if (meta.states.isNotEmpty) {
          _availableStates = meta.states;
          _loadingStates = false;
          if (_selectedInitialState != null &&
              !meta.states.any(
                (s) =>
                    s.name.toLowerCase() ==
                    _selectedInitialState!.toLowerCase(),
              )) {
            _selectedInitialState = null;
          }
        }
        _reconcileSelectedPriority();
      });
    } catch (_) {
      // Fallback seguro si el backend aún no expone `/workitem-types/metadata`
      // o falla la consulta: se conservan las 4 prioridades estándar.
      if (!mounted ||
          targetProjectEpoch != _projectEpoch ||
          targetMetaEpoch != _metadataEpoch) {
        return;
      }
      setState(() {
        _currentTypeMetadata = null;
        _reconcileSelectedPriority();
      });
    }
  }

  List<String> _parseTags() {
    return _tagsCtrl.text
        .split(RegExp(r'[,;]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
  }

  int? _parseParentId() {
    final raw = _parentIdCtrl.text.trim().replaceFirst('#', '');
    if (raw.isEmpty) return null;
    final parsed = int.tryParse(raw);
    if (parsed == null || parsed <= 0) return -1;
    return parsed;
  }

  Map<String, dynamic>? _parseCustomFields({bool updateError = false}) {
    final raw = _customFieldsCtrl.text.trim();
    if (raw.isEmpty) {
      if (updateError && _customFieldsError != null) {
        setState(() => _customFieldsError = null);
      }
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        if (updateError) {
          setState(
            () => _customFieldsError =
                'Debe ser un objeto JSON válido (ej. {"Custom.Ambiente": "QA"}).',
          );
        }
        return null;
      }
      if (updateError && _customFieldsError != null) {
        setState(() => _customFieldsError = null);
      }
      return Map<String, dynamic>.from(decoded);
    } catch (_) {
      if (updateError) {
        setState(
          () => _customFieldsError =
              'JSON inválido. Verifica comillas dobles y llaves.',
        );
      }
      return null;
    }
  }

  bool _validateStep(int step) {
    if (step == 0) {
      if (_effectiveWorkItemType.isEmpty) {
        setState(
          () => _step1Error = 'Especifica el tipo de Work Item a crear.',
        );
        return false;
      }
      if (_titleCtrl.text.trim().isEmpty) {
        setState(() => _step1Error = 'El título del Work Item es obligatorio.');
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _titleFocusNode.requestFocus();
        });
        return false;
      }
      setState(() => _step1Error = null);
      return true;
    }

    if (step == 1) {
      final parent = _parseParentId();
      if (parent != null && parent < 0) {
        setState(
          () => _step2Error =
              'El ID de Work Item padre debe ser un número entero positivo.',
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _parentFocusNode.requestFocus();
        });
        return false;
      }
      setState(() => _step2Error = null);
      return true;
    }

    if (step == 4) {
      if (_customFieldsVisualMode) {
        _syncJsonFromCustomFieldRows();
      }
      if (_customFieldsCtrl.text.trim().isNotEmpty) {
        final parsed = _parseCustomFields(updateError: true);
        if (parsed == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_customFieldsVisualMode) {
              _customFieldsFocusNode.requestFocus();
            }
          });
          return false;
        }
      } else if (_customFieldsError != null) {
        setState(() => _customFieldsError = null);
      }
      return true;
    }

    return true;
  }

  void _goToStep(int target) {
    if (_submitting) return;
    if (target == _currentStep) return;
    if (target < _currentStep) {
      setState(() {
        _stepDirection = -1;
        _currentStep = target;
      });
      _scheduleDraftSave(immediate: true);
      return;
    }
    for (int s = _currentStep; s < target; s++) {
      if (!_validateStep(s)) {
        setState(() {
          _stepDirection = s < _currentStep ? -1 : 1;
          _currentStep = s;
        });
        return;
      }
    }
    setState(() {
      _stepDirection = 1;
      _currentStep = target;
    });
    _scheduleDraftSave(immediate: true);
  }

  void _nextStep() {
    if (_submitting) return;
    if (!_validateStep(_currentStep)) return;
    if (_currentStep < _steps.length - 1) {
      setState(() {
        _stepDirection = 1;
        _currentStep++;
      });
      _scheduleDraftSave(immediate: true);
    }
  }

  void _prevStep() {
    if (_submitting) return;
    if (_currentStep > 0) {
      setState(() {
        _stepDirection = -1;
        _currentStep--;
      });
      _scheduleDraftSave(immediate: true);
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (!_validateStep(0)) {
      setState(() => _currentStep = 0);
      return;
    }
    if (!_validateStep(1)) {
      setState(() => _currentStep = 1);
      return;
    }
    if (!_validateStep(4)) {
      setState(() => _currentStep = 4);
      return;
    }

    final customFields = _parseCustomFields();
    final parentId = _parseParentId();
    final rawDesc = _descriptionCtrl.text.trim();
    final rawComment = _comentarioCtrl.text.trim();

    final descDraftUris = _extractReferencedDraftImageUris(rawDesc);
    final commentDraftUris = _extractReferencedDraftImageUris(rawComment);
    final allReferencedDraftUris = <String>{
      ...descDraftUris,
      ...commentDraftUris,
      for (final att in _pendingAttachments)
        ..._extractReferencedDraftImageUris(att.commentController.text),
    };

    final htmlDesc = (rawDesc.isEmpty || descDraftUris.isNotEmpty)
        ? null
        : await formatDevOpsCommentToHtml(rawDesc, project: _effectiveProject);
    final initialComment = (rawComment.isEmpty || commentDraftUris.isNotEmpty)
        ? null
        : await formatTrackedDevOpsCommentToHtml(
            rawComment,
            tracker: _commentMentionTracker,
            project: _effectiveProject,
          );

    final effectivePriority =
        (_supportsPriority &&
            _selectedPriority != null &&
            _effectiveAllowedPriorities.contains(_selectedPriority))
        ? _selectedPriority
        : null;

    final request = AzureDevOpsCreateWorkItemRequest(
      workItemType: _effectiveWorkItemType,
      title: _titleCtrl.text.trim(),
      project: _effectiveProject,
      description: htmlDesc,
      asignadoA: _assignedToCtrl.text.trim().isEmpty
          ? null
          : _assignedToCtrl.text.trim(),
      estadoInicial: _selectedInitialState,
      prioridad: effectivePriority,
      tags: _parseTags(),
      iterationPath: _iterationCtrl.text.trim().isEmpty
          ? null
          : _iterationCtrl.text.trim(),
      areaPath: _areaCtrl.text.trim().isEmpty ? null : _areaCtrl.text.trim(),
      parentWorkItemId: (parentId != null && parentId > 0) ? parentId : null,
      camposAdicionalesJson: customFields,
      comentario: initialComment,
      notificarInvolucrados: _notificarInvolucrados,
    );

    setState(() {
      _submitting = true;
      _submitError = null;
      _submitProgressText = 'Creando Work Item...';
    });

    bool retryAfterAuth = false;
    AzureDevOpsWorkItemSummary? created;
    try {
      created = await AzureDevOpsService.instance.crearWorkItem(request);
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed && mounted) {
          retryAfterAuth = true;
        } else if (mounted) {
          setState(() => _submitError = e.message);
        }
      } else {
        setState(() => _submitError = e.message);
        AppToast.error('No se pudo crear el Work Item: ${e.message}');
      }
    } catch (e) {
      if (!mounted) return;
      final clean = e.toString().replaceFirst('Exception: ', '');
      setState(() => _submitError = clean);
      AppToast.error('No se pudo crear el Work Item: $clean');
    }

    if (created == null) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _submitProgressText = null;
        });
      }
      if (retryAfterAuth && mounted) {
        await _submit();
      }
      return;
    }

    // Pipeline post-creación: subir imágenes inline referenciadas, actualizar
    // descripción/comentario con las URLs reales y subir archivos adjuntos.
    final postErrors = <String>[];
    final uploadedUrlByDraftUri = <String, String>{};
    AzureDevOpsWorkItemSummary finalWorkItem = created;

    if (allReferencedDraftUris.isNotEmpty) {
      final draftList = allReferencedDraftUris
          .map((u) => _draftInlineImages[u])
          .whereType<_DraftInlineImage>()
          .toList();
      for (var i = 0; i < draftList.length; i++) {
        final img = draftList[i];
        if (mounted) {
          setState(() {
            _submitProgressText =
                'Subiendo imagen ${i + 1}/${draftList.length}...';
          });
        }
        try {
          final uploaded = await AzureDevOpsService.instance
              .uploadInlineAttachment(
                fileName: img.fileName,
                bytes: img.bytes,
                project: finalWorkItem.project ?? created.project,
                workItemId: created.id,
              );
          if (uploaded.url.trim().isNotEmpty) {
            uploadedUrlByDraftUri[img.uri] = uploaded.url.trim();
          } else {
            postErrors.add('Imagen "${img.fileName}" sin URL devuelta');
          }
        } catch (e) {
          postErrors.add(
            'Imagen "${img.fileName}": ${e.toString().replaceFirst('Exception: ', '')}',
          );
        }
      }

      if (descDraftUris.isNotEmpty) {
        if (mounted) {
          setState(() => _submitProgressText = 'Actualizando descripción...');
        }
        try {
          final resolvedDesc = _replaceDraftImageUris(
            rawDesc,
            uploadedUrlByDraftUri,
          );
          finalWorkItem = await AzureDevOpsService.instance.actualizarWorkItem(
            created.id,
            camposAdicionalesJson: {
              'System.Description': markdownToDevOpsHtml(resolvedDesc),
            },
            notificarInvolucrados: false,
          );
        } catch (e) {
          postErrors.add(
            'Actualizar descripción: ${e.toString().replaceFirst('Exception: ', '')}',
          );
        }
      }

      if (commentDraftUris.isNotEmpty) {
        if (mounted) {
          setState(() => _submitProgressText = 'Publicando comentario...');
        }
        try {
          final resolvedComment = _replaceDraftImageUris(
            rawComment,
            uploadedUrlByDraftUri,
          );
          final htmlComment = await formatTrackedDevOpsCommentToHtml(
            resolvedComment,
            tracker: _commentMentionTracker,
            project: finalWorkItem.project ?? created.project,
          );
          await AzureDevOpsService.instance.agregarComentario(
            created.id,
            comentario: htmlComment,
            notificarInvolucrados: _notificarInvolucrados,
          );
        } catch (e) {
          postErrors.add(
            'Publicar comentario: ${e.toString().replaceFirst('Exception: ', '')}',
          );
        }
      }
    }

    if (_pendingAttachments.isNotEmpty) {
      for (var i = 0; i < _pendingAttachments.length; i++) {
        final att = _pendingAttachments[i];
        if (mounted) {
          setState(() {
            _submitProgressText =
                'Subiendo adjunto ${i + 1}/${_pendingAttachments.length}...';
          });
        }
        try {
          var attComment = att.commentController.text.trim();
          for (final entry in uploadedUrlByDraftUri.entries) {
            attComment = attComment.replaceAll(entry.key, entry.value);
          }
          await AzureDevOpsService.instance.uploadAttachment(
            created.id,
            fileName: att.fileName,
            bytes: att.bytes,
            comentario: attComment.isEmpty ? null : attComment,
            notificarInvolucrados: false,
            project: finalWorkItem.project ?? created.project,
          );
        } catch (e) {
          postErrors.add(
            'Adjunto "${att.fileName}": ${e.toString().replaceFirst('Exception: ', '')}',
          );
        }
      }
    }

    if (!mounted) return;
    if (postErrors.isNotEmpty) {
      AppToast.warning(
        'Work Item #${created.id} creado, pero hubo ${postErrors.length} error(es) al subir adjuntos/imágenes: ${postErrors.first}',
      );
    }
    _draftSaveDebounce?.cancel();
    _suppressDraftSaveOnDispose = true;
    await _saveRecentHistoryForProject();
    await AzureDevOpsCreateWorkItemDraftService.instance.clear();
    if (!mounted) return;
    setState(() {
      _submitting = false;
      _submitProgressText = null;
    });
    widget.onClose(
      AzureDevOpsCreateWorkItemResult(
        workItem: finalWorkItem,
        createLocalTicket: _createLocalTicket,
      ),
    );
  }

  Color _typeAccent(String type, ColorScheme cs) {
    final lower = type.trim().toLowerCase();
    if (lower.contains('bug') || lower.contains('impediment')) {
      return Colors.deepOrange;
    }
    if (lower.contains('solicitud') || lower.contains('mesa')) {
      return Colors.indigo;
    }
    if (lower.contains('task') || lower.contains('tarea')) {
      return Colors.amber.shade700;
    }
    if (lower.contains('backlog') || lower.contains('user story')) {
      return const Color(0xFF0078D4);
    }
    return cs.primary;
  }

  IconData _typeIcon(String type) {
    final lower = type.trim().toLowerCase();
    if (lower.contains('bug')) return Icons.bug_report_outlined;
    if (lower.contains('impediment')) return Icons.block_rounded;
    if (lower.contains('solicitud') || lower.contains('mesa')) {
      return Icons.support_agent_rounded;
    }
    if (lower.contains('task') || lower.contains('tarea')) {
      return Icons.check_box_outlined;
    }
    if (lower.contains('backlog') || lower.contains('user story')) {
      return Icons.bookmark_border_rounded;
    }
    return Icons.work_outline_rounded;
  }

  InputDecoration _inputDecoration({
    required ColorScheme cs,
    required bool isDark,
    required String hintText,
    IconData? prefixIcon,
    Widget? suffixIcon,
    String? errorText,
  }) {
    return InputDecoration(
      hintText: hintText,
      hintStyle: TextStyle(
        fontSize: 12.5,
        color: cs.onSurfaceVariant.withValues(alpha: 0.5),
      ),
      errorText: errorText,
      isDense: true,
      filled: true,
      fillColor: isDark
          ? cs.surfaceContainerHighest.withValues(alpha: 0.42)
          : cs.surfaceContainerLowest,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      prefixIcon: prefixIcon != null
          ? Icon(prefixIcon, size: 17, color: cs.primary)
          : null,
      suffixIcon: suffixIcon,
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

  Widget _buildFieldLabel(
    String text,
    ColorScheme cs, {
    String? badge,
    bool required = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Flexible(
            flex: badge != null ? 0 : 1,
            child: Text(
              text.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          if (required) ...[
            const SizedBox(width: 4),
            Text(
              '*',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: cs.error,
              ),
            ),
          ],
          if (badge != null) ...[
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                badge,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildErrorBanner(String message, ColorScheme cs, bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: cs.errorContainer.withValues(alpha: isDark ? 0.35 : 0.75),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: cs.error.withValues(alpha: 0.55)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 16, color: cs.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: isDark ? cs.onErrorContainer : cs.error,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepperHeader(ColorScheme cs, bool isDark) {
    bool stepHasError(int index) {
      if (index == 0) return _step1Error != null;
      if (index == 1) return _step2Error != null;
      if (index == 4) {
        return _customFieldsError != null || _submitError != null;
      }
      return false;
    }

    return Container(
      key: const ValueKey('create_wi_stepper'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.025)
            : cs.surfaceContainerLow.withValues(alpha: 0.65),
        border: Border(
          bottom: BorderSide(
            color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.55),
          ),
        ),
      ),
      child: Row(
        children: [
          for (int i = 0; i < _steps.length; i++) ...[
            Expanded(
              child: InkWell(
                key: ValueKey('create_wi_step_tab_$i'),
                onTap: () => _goToStep(i),
                borderRadius: BorderRadius.circular(10),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: i == _currentStep
                        ? cs.primary.withValues(alpha: isDark ? 0.2 : 0.11)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: stepHasError(i)
                          ? cs.error.withValues(alpha: 0.75)
                          : (i == _currentStep
                                ? cs.primary.withValues(alpha: 0.65)
                                : Colors.transparent),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: stepHasError(i)
                              ? cs.error
                              : (i < _currentStep
                                    ? Colors.green.shade600
                                    : (i == _currentStep
                                          ? cs.primary
                                          : cs.surfaceContainerHighest)),
                        ),
                        alignment: Alignment.center,
                        child: stepHasError(i)
                            ? Icon(
                                Icons.priority_high_rounded,
                                size: 14,
                                color: cs.onError,
                              )
                            : (i < _currentStep
                                  ? const Icon(
                                      Icons.check_rounded,
                                      size: 14,
                                      color: Colors.white,
                                    )
                                  : Text(
                                      '${i + 1}',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: i == _currentStep
                                            ? cs.onPrimary
                                            : cs.onSurfaceVariant,
                                      ),
                                    )),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    _steps[i].shortTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: i == _currentStep
                                          ? FontWeight.w700
                                          : FontWeight.w600,
                                      color: stepHasError(i)
                                          ? cs.error
                                          : (i == _currentStep
                                                ? cs.primary
                                                : cs.onSurface),
                                    ),
                                  ),
                                ),
                                if (i == 3 &&
                                    _pendingAttachments.isNotEmpty) ...[
                                  const SizedBox(width: 5),
                                  Container(
                                    key: const ValueKey(
                                      'create_wi_step_attachments_badge',
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: cs.primary.withValues(
                                        alpha: isDark ? 0.28 : 0.14,
                                      ),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      '${_pendingAttachments.length}',
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: cs.primary,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            Text(
                              _steps[i].subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                color: cs.onSurfaceVariant.withValues(
                                  alpha: 0.78,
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
            ),
            if (i < _steps.length - 1)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 16,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.45),
                ),
              ),
          ],
        ],
      ),
    );
  }

  // ── PASO 1: Tipo, Título y Estado Inicial ────────────────────────────────

  AzureDevOpsWorkItemTypeOption? get _selectedTypeOption {
    for (final opt in _workItemTypes) {
      if (opt.name.toLowerCase() == _selectedWorkItemType.toLowerCase()) {
        return opt;
      }
    }
    return null;
  }

  Widget _buildStep1(ColorScheme cs, bool isDark) {
    final selectedOpt = _selectedTypeOption;
    final selectedAccent =
        _parseHexColor(selectedOpt?.color) ??
        _typeAccent(_selectedWorkItemType, cs);
    final activeProjectLabel = selectedOpt?.project?.trim().isNotEmpty == true
        ? selectedOpt!.project!.trim()
        : (_effectiveProject ?? 'SirWeb');

    return SingleChildScrollView(
      key: const ValueKey('create_wi_step_0'),
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildFieldLabel(
            'Proyecto de Azure DevOps',
            cs,
            badge: _loadingProjects
                ? 'Cargando proyectos...'
                : (_availableProjects.isNotEmpty
                      ? '${_availableProjects.length} proyectos disponibles'
                      : 'Default: SirWeb'),
          ),
          Row(
            children: [
              Expanded(
                child: DevOpsProjectSelector(
                  triggerKey: const ValueKey('create_wi_project_selector'),
                  availableProjects: _availableProjects,
                  selectedProject: _selectedProject,
                  loading: _loadingProjects,
                  dense: false,
                  onRefresh: () => unawaited(_loadProjects()),
                  onChanged: (project) => unawaited(_onProjectChanged(project)),
                ),
              ),
              const SizedBox(width: 8),
              Tooltip(
                message:
                    'Recargar tipos de Work Item del proyecto seleccionado',
                child: IconButton.outlined(
                  key: const ValueKey('create_wi_apply_project_btn'),
                  onPressed: _loadingTypes
                      ? null
                      : () => unawaited(
                          _reloadCatalogsForProject(forceRefresh: true),
                        ),
                  icon: const Icon(Icons.sync_rounded, size: 17),
                  style: IconButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _buildFieldLabel(
            'Tipo de Work Item',
            cs,
            required: true,
            badge: _loadingTypes
                ? 'Consultando tipos desde el servidor...'
                : (_typesLoadedFromServer
                      ? '${_workItemTypes.length} tipos · $activeProjectLabel'
                      : '${_workItemTypes.length} tipos disponibles'),
          ),
          Row(
            children: [
              Expanded(
                child: MenuAnchor(
                  controller: _typeMenuController,
                  style: MenuStyle(
                    backgroundColor: WidgetStatePropertyAll(
                      isDark ? const Color(0xFF26262B) : cs.surface,
                    ),
                    elevation: const WidgetStatePropertyAll(8),
                    maximumSize: const WidgetStatePropertyAll(
                      Size(double.infinity, 320),
                    ),
                    shape: WidgetStatePropertyAll(
                      RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(
                          color: cs.outlineVariant.withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                  ),
                  menuChildren: [
                    if (_workItemTypes.isEmpty)
                      MenuItemButton(
                        onPressed: null,
                        child: Text(
                          _loadingTypes
                              ? 'Cargando tipos del proyecto...'
                              : 'No hay tipos disponibles para $activeProjectLabel',
                          style: TextStyle(
                            fontSize: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    for (final opt in _workItemTypes)
                      MenuItemButton(
                        key: ValueKey('create_wi_type_option_${opt.name}'),
                        leadingIcon: Icon(
                          _typeIcon(opt.name),
                          size: 16,
                          color:
                              _parseHexColor(opt.color) ??
                              _typeAccent(opt.name, cs),
                        ),
                        trailingIcon:
                            _selectedWorkItemType.toLowerCase() ==
                                opt.name.toLowerCase()
                            ? Icon(
                                Icons.check_rounded,
                                size: 16,
                                color: cs.primary,
                              )
                            : null,
                        onPressed: () {
                          setState(() {
                            _selectedWorkItemType = opt.name;
                            _selectedInitialState = null;
                            _currentTypeMetadata = null;
                            _step1Error = null;
                          });
                          _hasUserModifiedFields = true;
                          _scheduleDraftSave(immediate: true);
                          unawaited(_loadStatesForCurrentType());
                          unawaited(_loadMetadataForCurrentType());
                        },
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              opt.name,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (opt.description != null &&
                                opt.description!.trim().isNotEmpty)
                              Text(
                                opt.description!.trim(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: cs.onSurfaceVariant.withValues(
                                    alpha: 0.78,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                  builder: (ctx, controller, _) {
                    return InkWell(
                      key: const ValueKey('create_wi_type_selector'),
                      borderRadius: BorderRadius.circular(10),
                      onTap: _loadingTypes
                          ? null
                          : () {
                              if (controller.isOpen) {
                                controller.close();
                              } else {
                                controller.open();
                              }
                            },
                      child: InputDecorator(
                        decoration: _inputDecoration(
                          cs: cs,
                          isDark: isDark,
                          hintText: 'Selecciona el tipo de Work Item',
                          prefixIcon: _typeIcon(_selectedWorkItemType),
                          suffixIcon: _loadingTypes
                              ? const Padding(
                                  padding: EdgeInsets.all(10),
                                  child: SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                                )
                              : Icon(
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
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: _selectedWorkItemType.isEmpty
                                    ? cs.onSurfaceVariant.withValues(
                                        alpha: 0.35,
                                      )
                                    : selectedAccent,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _selectedWorkItemType.isNotEmpty
                                    ? _selectedWorkItemType
                                    : (_loadingTypes
                                          ? 'Cargando tipos de $activeProjectLabel...'
                                          : 'Sin tipos disponibles'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: _selectedWorkItemType.isNotEmpty
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: _selectedWorkItemType.isNotEmpty
                                      ? cs.onSurface
                                      : cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 8),
              Tooltip(
                message: 'Recargar tipos de Work Item desde el servidor',
                child: IconButton.outlined(
                  key: const ValueKey('create_wi_reload_types_btn'),
                  onPressed: _loadingTypes
                      ? null
                      : () => unawaited(
                          _reloadCatalogsForProject(forceRefresh: true),
                        ),
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                  style: IconButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          _buildFieldLabel(
            'Título del Work Item',
            cs,
            required: true,
            badge: 'System.Title',
          ),
          TextField(
            key: const ValueKey('create_wi_title_field'),
            controller: _titleCtrl,
            focusNode: _titleFocusNode,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: _inputDecoration(
              cs: cs,
              isDark: isDark,
              hintText:
                  'Describe de forma clara y concisa el requerimiento o incidencia',
              prefixIcon: Icons.title_rounded,
            ),
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
            ),
            onChanged: (_) {
              if (_step1Error != null) setState(() => _step1Error = null);
            },
          ),
          const SizedBox(height: 18),
          _buildFieldLabel(
            'Estado inicial',
            cs,
            badge: _loadingStates
                ? 'Consultando estados...'
                : (_availableStates.isNotEmpty
                      ? '${_availableStates.length} estados · Opcional'
                      : 'Opcional (por defecto de Azure DevOps)'),
          ),
          MenuAnchor(
            controller: _stateMenuController,
            style: MenuStyle(
              backgroundColor: WidgetStatePropertyAll(
                isDark ? const Color(0xFF26262B) : cs.surface,
              ),
              elevation: const WidgetStatePropertyAll(8),
              shape: WidgetStatePropertyAll(
                RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: BorderSide(
                    color: cs.outlineVariant.withValues(alpha: 0.6),
                  ),
                ),
              ),
            ),
            menuChildren: [
              MenuItemButton(
                leadingIcon: const Icon(Icons.auto_awesome_outlined, size: 16),
                onPressed: () {
                  setState(() => _selectedInitialState = null);
                  _hasUserModifiedFields = true;
                  _scheduleDraftSave(immediate: true);
                },
                child: const Text(
                  'Por defecto del tipo en Azure DevOps',
                  style: TextStyle(fontSize: 12.5),
                ),
              ),
              if (_availableStates.isNotEmpty) const Divider(height: 6),
              for (final st in _availableStates)
                MenuItemButton(
                  leadingIcon: Icon(
                    Icons.circle,
                    size: 10,
                    color: _parseHexColor(st.color) ?? cs.primary,
                  ),
                  onPressed: () {
                    setState(() => _selectedInitialState = st.name);
                    _hasUserModifiedFields = true;
                    _scheduleDraftSave(immediate: true);
                  },
                  child: Text(st.name, style: const TextStyle(fontSize: 12.5)),
                ),
            ],
            builder: (ctx, controller, _) {
              return InkWell(
                key: const ValueKey('create_wi_state_selector'),
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  if (controller.isOpen) {
                    controller.close();
                  } else {
                    controller.open();
                  }
                },
                child: InputDecorator(
                  decoration: _inputDecoration(
                    cs: cs,
                    isDark: isDark,
                    hintText: 'Por defecto del tipo en Azure DevOps',
                    prefixIcon: Icons.flag_outlined,
                    suffixIcon: _loadingStates
                        ? const Padding(
                            padding: EdgeInsets.all(10),
                            child: SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : Icon(
                            controller.isOpen
                                ? Icons.keyboard_arrow_up_rounded
                                : Icons.keyboard_arrow_down_rounded,
                            size: 18,
                            color: cs.onSurfaceVariant,
                          ),
                  ),
                  child: Text(
                    _selectedInitialState ??
                        'Por defecto del tipo en Azure DevOps',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: _selectedInitialState != null
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: _selectedInitialState != null
                          ? cs.onSurface
                          : cs.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  ),
                ),
              );
            },
          ),
          if (_step1Error != null) ...[
            const SizedBox(height: 14),
            _buildErrorBanner(_step1Error!, cs, isDark),
          ],
        ],
      ),
    );
  }

  // ── PASO 2: Descripción Markdown y Work Item Padre ───────────────────────

  Widget _buildStep2(ColorScheme cs, bool isDark) {
    final templates = _templatesForCurrentType();
    final parsedParent = _parseParentId();
    final canVerifyParent = parsedParent != null && parsedParent > 0;

    return SingleChildScrollView(
      key: const ValueKey('create_wi_step_1'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (templates.isNotEmpty) ...[
            Row(
              children: [
                Icon(Icons.auto_awesome_outlined, size: 14, color: cs.primary),
                const SizedBox(width: 6),
                Text(
                  'Plantillas rápidas (${_effectiveWorkItemType.isEmpty ? 'General' : _effectiveWorkItemType}):',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (int idx = 0; idx < templates.length; idx++)
                  ActionChip(
                    key: ValueKey('create_wi_desc_template_$idx'),
                    avatar: Icon(
                      templates[idx].icon,
                      size: 14,
                      color: cs.primary,
                    ),
                    label: Text(
                      templates[idx].label,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: cs.primary,
                      ),
                    ),
                    backgroundColor: cs.primary.withValues(
                      alpha: isDark ? 0.16 : 0.08,
                    ),
                    side: BorderSide(color: cs.primary.withValues(alpha: 0.3)),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onPressed: () => _applyDescriptionTemplate(templates[idx]),
                  ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          DevOpsMarkdownEditor(
            key: const ValueKey('create_wi_description_editor'),
            textFieldKey: const ValueKey('create_wi_description_field'),
            title: 'Descripción',
            referenceName: 'System.Description',
            helperText:
                'Escribe en Markdown, pega imágenes con Ctrl+V o arrástralas aquí. Se subirán automáticamente al crear el Work Item.',
            controller: _descriptionCtrl,
            hintText:
                'Describe el contexto, pasos de reproducción, alcance funcional o criterios técnicos...',
            icon: Icons.description_outlined,
            startInPreviewWhenNotEmpty: false,
            minLines: 7,
            maxLines: 12,
            onUploadImage: _registerDraftInlineImage,
            localImageResolver: _resolveDraftInlineImage,
          ),
          const SizedBox(height: 16),
          _buildFieldLabel(
            'Work Item padre (opcional)',
            cs,
            badge: 'Relación Hierarchy-Reverse',
          ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('create_wi_parent_field'),
                  controller: _parentIdCtrl,
                  focusNode: _parentFocusNode,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[0-9#]')),
                  ],
                  decoration: _inputDecoration(
                    cs: cs,
                    isDark: isDark,
                    hintText: 'Ej: 339737 (dejar vacío si no tiene padre)',
                    prefixIcon: Icons.account_tree_outlined,
                    suffixIcon: _parentIdCtrl.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear_rounded, size: 16),
                            tooltip: 'Limpiar padre',
                            onPressed: () {
                              _parentIdCtrl.clear();
                              _scheduleParentLookup();
                              if (_step2Error != null) {
                                setState(() => _step2Error = null);
                              } else {
                                setState(() {});
                              }
                            },
                          )
                        : null,
                  ),
                  onChanged: (_) {
                    if (_step2Error != null) {
                      setState(() => _step2Error = null);
                    } else {
                      setState(() {});
                    }
                    _scheduleParentLookup();
                  },
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const ValueKey('create_wi_verify_parent_btn'),
                onPressed: (!canVerifyParent || _loadingParentPreview)
                    ? null
                    : () => _scheduleParentLookup(immediate: true),
                icon: _loadingParentPreview
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.verified_outlined, size: 15),
                label: const Text(
                  'Verificar',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 11,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
          ),
          if (_parentPreview != null) ...[
            const SizedBox(height: 8),
            Container(
              key: const ValueKey('create_wi_parent_preview_card'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.green.withValues(alpha: isDark ? 0.14 : 0.07),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: Colors.green.withValues(alpha: isDark ? 0.45 : 0.35),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _typeIcon(_parentPreview!.summary.workItemType),
                    size: 16,
                    color: _typeAccent(
                      _parentPreview!.summary.workItemType,
                      cs,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '#${_parentPreview!.summary.id} · ${_parentPreview!.summary.title}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                        Text(
                          '${_parentPreview!.summary.workItemType} · ${_parentPreview!.summary.state}${(_parentPreview!.summary.assignedTo ?? '').trim().isNotEmpty ? ' · ${_parentPreview!.summary.assignedTo}' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    Icons.check_circle_rounded,
                    size: 16,
                    color: Colors.green.shade600,
                  ),
                ],
              ),
            ),
          ] else if (_parentPreviewError != null) ...[
            const SizedBox(height: 8),
            Container(
              key: const ValueKey('create_wi_parent_preview_error'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: cs.errorContainer.withValues(alpha: isDark ? 0.3 : 0.55),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: cs.error.withValues(alpha: 0.45)),
              ),
              child: Row(
                children: [
                  Icon(Icons.error_outline_rounded, size: 15, color: cs.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _parentPreviewError!,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: isDark ? cs.onErrorContainer : cs.error,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_step2Error != null) ...[
            const SizedBox(height: 12),
            _buildErrorBanner(_step2Error!, cs, isDark),
          ],
        ],
      ),
    );
  }

  // ── PASO 3: Clasificación y Asignación ───────────────────────────────────

  Widget _buildStep3(ColorScheme cs, bool isDark) {
    final myIdentity = _resolveCurrentUserIdentity();
    final assignedIsMe =
        myIdentity.isNotEmpty &&
        _assignedToCtrl.text.trim().toLowerCase() == myIdentity.toLowerCase();

    return SingleChildScrollView(
      key: const ValueKey('create_wi_step_2'),
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: _buildFieldLabel(
                  'Asignado a',
                  cs,
                  badge: 'Nombre o correo',
                ),
              ),
              if (myIdentity.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4, left: 8),
                  child: ActionChip(
                    key: const ValueKey('create_wi_assign_me_chip'),
                    avatar: Icon(
                      assignedIsMe
                          ? Icons.check_circle_rounded
                          : Icons.person_outline_rounded,
                      size: 14,
                      color: assignedIsMe ? cs.onPrimary : cs.primary,
                    ),
                    label: Text(
                      assignedIsMe ? 'Asignado a mí' : 'Asignarme a mí',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: assignedIsMe ? cs.onPrimary : cs.primary,
                      ),
                    ),
                    backgroundColor: assignedIsMe
                        ? cs.primary
                        : cs.primary.withValues(alpha: isDark ? 0.18 : 0.1),
                    side: BorderSide(color: cs.primary.withValues(alpha: 0.4)),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onPressed: () {
                      setState(() {
                        if (assignedIsMe) {
                          _assignedToCtrl.clear();
                        } else {
                          _assignedToCtrl.text = myIdentity;
                        }
                      });
                    },
                  ),
                ),
            ],
          ),
          TextField(
            key: const ValueKey('create_wi_assigned_to_field'),
            controller: _assignedToCtrl,
            decoration: _inputDecoration(
              cs: cs,
              isDark: isDark,
              hintText: 'Ej: eoliva@humano.com.do (opcional)',
              prefixIcon: Icons.person_outline_rounded,
              suffixIcon: _assignedToCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear_rounded, size: 16),
                      tooltip: 'Limpiar asignación',
                      onPressed: () => setState(() => _assignedToCtrl.clear()),
                    )
                  : null,
            ),
            onChanged: (_) => setState(() {}),
          ),
          if (_recentAssignedTo.isNotEmpty) ...[
            const SizedBox(height: 6),
            _buildRecentSuggestionChips(
              keyPrefix: 'create_wi_recent_assigned',
              items: _recentAssignedTo,
              activeValue: _assignedToCtrl.text.trim(),
              cs: cs,
              isDark: isDark,
              onSelect: (val) {
                setState(() => _assignedToCtrl.text = val);
                _hasUserModifiedFields = true;
                _scheduleDraftSave();
              },
            ),
          ],
          if (_supportsPriority && _effectiveAllowedPriorities.isNotEmpty) ...[
            const SizedBox(height: 16),
            _buildFieldLabel('Prioridad', cs, badge: '1 = más alta'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final val in _effectiveAllowedPriorities)
                  Builder(
                    builder: (context) {
                      final opt = _priorityVisualForValue(val, cs);
                      return ChoiceChip(
                        key: ValueKey('create_wi_priority_${opt.value}'),
                        label: Text(
                          opt.label,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: _selectedPriority == opt.value
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                        selected: _selectedPriority == opt.value,
                        selectedColor: opt.color.withValues(
                          alpha: isDark ? 0.3 : 0.16,
                        ),
                        side: BorderSide(
                          color: _selectedPriority == opt.value
                              ? opt.color
                              : cs.outlineVariant.withValues(alpha: 0.6),
                        ),
                        onSelected: (selected) {
                          setState(() {
                            _selectedPriority = selected ? opt.value : null;
                            _priorityClearedByUser = !selected;
                          });
                          _hasUserModifiedFields = true;
                          _scheduleDraftSave(immediate: true);
                        },
                      );
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          _buildFieldLabel('Etiquetas (Tags)', cs, badge: 'Separadas por coma'),
          TextField(
            key: const ValueKey('create_wi_tags_field'),
            controller: _tagsCtrl,
            decoration: _inputDecoration(
              cs: cs,
              isDark: isDark,
              hintText: 'Ej: SirWeb, Pase, QA',
              prefixIcon: Icons.sell_outlined,
            ),
            onChanged: (_) => setState(() {}),
          ),
          if (_parseTags().isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in _parseTags())
                  InputChip(
                    label: Text(
                      tag,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: cs.primary,
                      ),
                    ),
                    backgroundColor: cs.primary.withValues(
                      alpha: isDark ? 0.2 : 0.1,
                    ),
                    side: BorderSide(color: cs.primary.withValues(alpha: 0.35)),
                    deleteIconColor: cs.primary,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onDeleted: () => _removeTag(tag),
                  ),
              ],
            ),
          ],
          if (_recentTags.isNotEmpty) ...[
            const SizedBox(height: 6),
            _buildRecentSuggestionChips(
              keyPrefix: 'create_wi_recent_tag',
              items: _recentTags
                  .where(
                    (t) => !_parseTags().any(
                      (active) => active.toLowerCase() == t.toLowerCase(),
                    ),
                  )
                  .toList(),
              cs: cs,
              isDark: isDark,
              prefixLabel: 'Recientes:',
              onSelect: _appendTag,
            ),
          ],
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildFieldLabel('Iteration Path', cs),
                    TextField(
                      key: const ValueKey('create_wi_iteration_field'),
                      controller: _iterationCtrl,
                      decoration: _inputDecoration(
                        cs: cs,
                        isDark: isDark,
                        hintText: r'Ej: SirWeb\Sprint 50',
                        prefixIcon: Icons.timeline_rounded,
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    if (_recentIterations.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _buildRecentSuggestionChips(
                        keyPrefix: 'create_wi_recent_iteration',
                        items: _recentIterations,
                        activeValue: _iterationCtrl.text.trim(),
                        cs: cs,
                        isDark: isDark,
                        onSelect: (val) {
                          setState(() => _iterationCtrl.text = val);
                          _hasUserModifiedFields = true;
                          _scheduleDraftSave();
                        },
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildFieldLabel('Area Path', cs),
                    TextField(
                      key: const ValueKey('create_wi_area_field'),
                      controller: _areaCtrl,
                      decoration: _inputDecoration(
                        cs: cs,
                        isDark: isDark,
                        hintText: r'Ej: SirWeb\Desarrollo',
                        prefixIcon: Icons.workspaces_outline,
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    if (_recentAreas.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      _buildRecentSuggestionChips(
                        keyPrefix: 'create_wi_recent_area',
                        items: _recentAreas,
                        activeValue: _areaCtrl.text.trim(),
                        cs: cs,
                        isDark: isDark,
                        onSelect: (val) {
                          setState(() => _areaCtrl.text = val);
                          _hasUserModifiedFields = true;
                          _scheduleDraftSave();
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRecentSuggestionChips({
    required String keyPrefix,
    required List<String> items,
    required ColorScheme cs,
    required bool isDark,
    required ValueChanged<String> onSelect,
    String? activeValue,
    String? prefixLabel,
  }) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (prefixLabel != null)
          Text(
            prefixLabel,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: cs.onSurfaceVariant.withValues(alpha: 0.78),
            ),
          )
        else
          Icon(
            Icons.history_rounded,
            size: 13,
            color: cs.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        for (int i = 0; i < items.length; i++)
          Builder(
            builder: (context) {
              final item = items[i];
              final isSelected =
                  activeValue != null &&
                  activeValue.isNotEmpty &&
                  activeValue.toLowerCase() == item.toLowerCase();
              return InkWell(
                key: ValueKey('${keyPrefix}_$i'),
                borderRadius: BorderRadius.circular(6),
                onTap: () => onSelect(item),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? cs.primary.withValues(alpha: isDark ? 0.28 : 0.16)
                        : (isDark
                              ? Colors.white.withValues(alpha: 0.05)
                              : cs.surfaceContainerHighest.withValues(
                                  alpha: 0.55,
                                )),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: isSelected
                          ? cs.primary.withValues(alpha: 0.6)
                          : cs.outlineVariant.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Text(
                    item,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: isSelected
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: isSelected ? cs.primary : cs.onSurfaceVariant,
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  // ── PASO 4: Archivos adjuntos opcionales ─────────────────────────────────

  Widget _buildStepAttachments(ColorScheme cs, bool isDark) {
    final totalBytes = _pendingAttachments.fold<int>(
      0,
      (sum, item) => sum + item.sizeBytes,
    );

    return SingleChildScrollView(
      key: const ValueKey('create_wi_step_3'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildFieldLabel(
            'Archivos adjuntos (opcional)',
            cs,
            badge: _pendingAttachments.isEmpty
                ? 'Se subirán automáticamente al crear el Work Item'
                : '${_pendingAttachments.length} archivo(s) · ${_formatBytes(totalBytes)}',
          ),
          DropTarget(
            onDragEntered: (_) {
              if (mounted) setState(() => _draggingAttachments = true);
            },
            onDragExited: (_) {
              if (mounted) setState(() => _draggingAttachments = false);
            },
            onDragDone: _handleDropAttachments,
            child: AnimatedContainer(
              key: const ValueKey('create_wi_attachments_dropzone'),
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
              decoration: BoxDecoration(
                color: _draggingAttachments
                    ? cs.primary.withValues(alpha: isDark ? 0.2 : 0.1)
                    : (isDark
                          ? cs.surfaceContainerHighest.withValues(alpha: 0.28)
                          : cs.surfaceContainerLow.withValues(alpha: 0.65)),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _draggingAttachments
                      ? cs.primary
                      : cs.outlineVariant.withValues(
                          alpha: isDark ? 0.45 : 0.7,
                        ),
                  width: _draggingAttachments ? 1.8 : 1.1,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _draggingAttachments
                        ? Icons.file_download_outlined
                        : Icons.cloud_upload_outlined,
                    size: 32,
                    color: _draggingAttachments
                        ? cs.primary
                        : cs.onSurfaceVariant.withValues(alpha: 0.78),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _draggingAttachments
                        ? 'Suelta los archivos aquí para agregarlos'
                        : 'Arrastra y suelta archivos aquí o selecciónalos desde tu equipo',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.8,
                      fontWeight: FontWeight.w600,
                      color: _draggingAttachments ? cs.primary : cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Puedes adjuntar scripts SQL, capturas, PDFs, documentos o logs. Se subirán al Work Item apenas se cree.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11.2,
                      color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.tonalIcon(
                        key: const ValueKey('create_wi_pick_attachments_btn'),
                        onPressed: _submitting ? null : _pickPendingAttachments,
                        icon: const Icon(Icons.folder_open_rounded, size: 16),
                        label: const Text(
                          'Seleccionar archivos',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('create_wi_paste_attachment_btn'),
                        onPressed: _submitting
                            ? null
                            : _pasteClipboardImageAsAttachment,
                        icon: const Icon(Icons.content_paste_rounded, size: 15),
                        label: const Text(
                          'Pegar imagen del portapapeles',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (_pendingAttachments.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.025)
                    : cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 16,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.78),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'No hay archivos agregados todavía. Este paso es opcional: puedes continuar directamente a Confirmación.',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else ...[
            Row(
              children: [
                Text(
                  'ARCHIVOS LISTOS PARA SUBIR (${_pendingAttachments.length})',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  key: const ValueKey('create_wi_clear_attachments_btn'),
                  onPressed: _submitting
                      ? null
                      : () {
                          setState(() {
                            for (final att in _pendingAttachments) {
                              att.dispose();
                            }
                            _pendingAttachments.clear();
                          });
                        },
                  icon: const Icon(Icons.delete_sweep_outlined, size: 15),
                  label: const Text(
                    'Quitar todos',
                    style: TextStyle(fontSize: 11.5),
                  ),
                  style: TextButton.styleFrom(
                    foregroundColor: cs.error,
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            for (final att in _pendingAttachments)
              Container(
                key: ValueKey('create_wi_attachment_item_${att.id}'),
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isDark
                      ? cs.surfaceContainerHighest.withValues(alpha: 0.3)
                      : cs.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(
                      alpha: isDark ? 0.4 : 0.65,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(
                              alpha: isDark ? 0.18 : 0.1,
                            ),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: cs.outlineVariant.withValues(alpha: 0.35),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          alignment: Alignment.center,
                          child: _isImageFileName(att.fileName)
                              ? Image.memory(
                                  att.bytes,
                                  key: ValueKey(
                                    'create_wi_attachment_thumb_${att.id}',
                                  ),
                                  width: 38,
                                  height: 38,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) => Icon(
                                    _attachmentIcon(att.fileName),
                                    size: 18,
                                    color: cs.primary,
                                  ),
                                )
                              : Icon(
                                  _attachmentIcon(att.fileName),
                                  size: 18,
                                  color: cs.primary,
                                ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                att.fileName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                              Text(
                                _formatBytes(att.sizeBytes),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: cs.onSurfaceVariant.withValues(
                                    alpha: 0.8,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          key: ValueKey(
                            'create_wi_remove_attachment_${att.id}',
                          ),
                          tooltip: 'Quitar adjunto',
                          icon: Icon(
                            Icons.close_rounded,
                            size: 17,
                            color: cs.onSurfaceVariant,
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: _submitting
                              ? null
                              : () => _removePendingAttachment(att.id),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    IgnorePointer(
                      ignoring: _submitting,
                      child: Opacity(
                        opacity: _submitting ? 0.6 : 1.0,
                        child: DevOpsMarkdownEditor(
                          title: 'Comentario del adjunto (opcional)',
                          icon: Icons.short_text_rounded,
                          textFieldKey: ValueKey(
                            'create_wi_attachment_comment_${att.id}',
                          ),
                          controller: att.commentController,
                          hintText:
                              'Comentario opcional para este adjunto (usa @ para mencionar o pega imágenes)...',
                          startInPreviewWhenNotEmpty: false,
                          minLines: 2,
                          maxLines: 4,
                          onUploadImage: _registerDraftInlineImage,
                          localImageResolver: _resolveDraftInlineImage,
                          onChanged: () => setState(() {}),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  // ── PASO 5: Avanzado, Resumen y Confirmación ─────────────────────────────

  Widget _buildStep5(ColorScheme cs, bool isDark) {
    final tags = _parseTags();
    final parentId = _parseParentId();
    final referencedInlineCount = {
      ..._extractReferencedDraftImageUris(_descriptionCtrl.text),
      ..._extractReferencedDraftImageUris(_comentarioCtrl.text),
      for (final att in _pendingAttachments)
        ..._extractReferencedDraftImageUris(att.commentController.text),
    }.length;
    final missingInlineUris = _missingReferencedInlineImages();
    return SingleChildScrollView(
      key: const ValueKey('create_wi_step_4'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: isDark
                  ? cs.surfaceContainerHighest.withValues(alpha: 0.32)
                  : cs.surfaceContainerLow.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: isDark ? 0.4 : 0.65),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      _typeIcon(_effectiveWorkItemType),
                      size: 17,
                      color: _typeAccent(_effectiveWorkItemType, cs),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Resumen del nuevo Work Item',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: _typeAccent(
                          _effectiveWorkItemType,
                          cs,
                        ).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        _effectiveWorkItemType,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: _typeAccent(_effectiveWorkItemType, cs),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  _titleCtrl.text.trim(),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 14,
                  runSpacing: 6,
                  children: [
                    _summaryKV('Proyecto', _effectiveProject ?? 'SirWeb', cs),
                    _summaryKV(
                      'Estado',
                      _selectedInitialState ?? 'Por defecto',
                      cs,
                    ),
                    _summaryKV(
                      'Asignado',
                      _assignedToCtrl.text.trim().isEmpty
                          ? 'Sin asignar'
                          : _assignedToCtrl.text.trim(),
                      cs,
                    ),
                    if (_supportsPriority && _selectedPriority != null)
                      _summaryKV('Prioridad', '$_selectedPriority', cs),
                    if (parentId != null && parentId > 0)
                      _summaryKV(
                        'Padre',
                        _parentPreview != null &&
                                _parentPreview!.summary.id == parentId
                            ? '#$parentId · ${_parentPreview!.summary.title}'
                            : '#$parentId',
                        cs,
                      ),
                    if (_iterationCtrl.text.trim().isNotEmpty)
                      _summaryKV('Iteration', _iterationCtrl.text.trim(), cs),
                    if (_areaCtrl.text.trim().isNotEmpty)
                      _summaryKV('Area', _areaCtrl.text.trim(), cs),
                    if (tags.isNotEmpty)
                      _summaryKV('Tags', tags.join(', '), cs),
                    _summaryKV(
                      'Descripción',
                      _descriptionCtrl.text.trim().isEmpty
                          ? 'Vacía'
                          : '${_descriptionCtrl.text.trim().length} caracteres',
                      cs,
                    ),
                    if (referencedInlineCount > 0)
                      _summaryKV(
                        'Imágenes inline',
                        '$referencedInlineCount',
                        cs,
                      ),
                    if (_pendingAttachments.isNotEmpty)
                      _summaryKV(
                        'Adjuntos',
                        '${_pendingAttachments.length} archivo(s)',
                        cs,
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Divider(
                  height: 1,
                  color: cs.outlineVariant.withValues(alpha: 0.35),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final entry in const [
                      (step: 0, label: 'Editar Identificación'),
                      (step: 1, label: 'Editar Descripción'),
                      (step: 2, label: 'Editar Clasificación'),
                      (step: 3, label: 'Editar Adjuntos'),
                    ])
                      InkWell(
                        key: ValueKey('create_wi_summary_edit_${entry.step}'),
                        borderRadius: BorderRadius.circular(6),
                        onTap: _submitting ? null : () => _goToStep(entry.step),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(
                              alpha: isDark ? 0.14 : 0.08,
                            ),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: cs.primary.withValues(alpha: 0.28),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.edit_outlined,
                                size: 11.5,
                                color: cs.primary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                entry.label,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.primary,
                                ),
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
          if (_descriptionCtrl.text.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              key: const ValueKey('create_wi_summary_desc_preview_box'),
              decoration: BoxDecoration(
                color: isDark
                    ? cs.surfaceContainerLow
                    : cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: cs.outlineVariant.withValues(
                    alpha: isDark ? 0.35 : 0.55,
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  InkWell(
                    key: const ValueKey('create_wi_summary_desc_toggle'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => setState(
                      () => _showDescriptionPreviewInSummary =
                          !_showDescriptionPreviewInSummary,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.preview_rounded,
                            size: 15,
                            color: cs.primary,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              'Vista previa de descripción',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface,
                              ),
                            ),
                          ),
                          Icon(
                            _showDescriptionPreviewInSummary
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            size: 18,
                            color: cs.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_showDescriptionPreviewInSummary) ...[
                    Divider(
                      height: 1,
                      color: cs.outlineVariant.withValues(alpha: 0.4),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 200),
                        child: SingleChildScrollView(
                          child: DevOpsMarkdownView(
                            data: _descriptionCtrl.text.trim(),
                            localImageResolver: (uri) =>
                                _draftInlineImages[uri]?.bytes,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (missingInlineUris.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              key: const ValueKey('create_wi_missing_inline_warning'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: isDark ? 0.16 : 0.1),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: Colors.amber.shade700.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 16,
                    color: Colors.amber.shade700,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Hay ${missingInlineUris.length} imagen(es) inline referenciada(s) en Markdown cuyo archivo temporal ya no existe. Vuelve a pegarlas antes de crear o se omitirán.',
                      style: TextStyle(fontSize: 11.5, color: cs.onSurface),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _buildFieldLabel(
                  'Campos personalizados (opcional)',
                  cs,
                  badge: 'camposAdicionalesJson',
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 4, left: 8),
                child: SegmentedButton<bool>(
                  key: const ValueKey('create_wi_custom_fields_mode_toggle'),
                  segments: const [
                    ButtonSegment<bool>(
                      value: false,
                      label: Text('JSON', style: TextStyle(fontSize: 11)),
                      icon: Icon(Icons.data_object_rounded, size: 13),
                    ),
                    ButtonSegment<bool>(
                      value: true,
                      label: Text('Visual', style: TextStyle(fontSize: 11)),
                      icon: Icon(Icons.table_rows_outlined, size: 13),
                    ),
                  ],
                  selected: {_customFieldsVisualMode},
                  onSelectionChanged: _submitting
                      ? null
                      : (sel) => _toggleCustomFieldsMode(sel.first),
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ),
            ],
          ),
          if (!_customFieldsVisualMode)
            TextField(
              key: const ValueKey('create_wi_custom_fields_field'),
              controller: _customFieldsCtrl,
              focusNode: _customFieldsFocusNode,
              minLines: 3,
              maxLines: 5,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 12,
                color: cs.onSurface,
              ),
              decoration: _inputDecoration(
                cs: cs,
                isDark: isDark,
                hintText: '{"Custom.Ambiente": "QA"}',
                errorText: _customFieldsError,
              ),
              onChanged: (_) => _parseCustomFields(updateError: true),
            )
          else
            Container(
              key: const ValueKey('create_wi_custom_fields_visual_editor'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: isDark
                    ? cs.surfaceContainerHighest.withValues(alpha: 0.24)
                    : cs.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: cs.outlineVariant.withValues(alpha: 0.6),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (int i = 0; i < _customFieldRows.length; i++) ...[
                    if (i > 0) const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          flex: 5,
                          child: TextField(
                            key: ValueKey('create_wi_cf_key_$i'),
                            controller: _customFieldRows[i].keyController,
                            enabled: !_submitting,
                            style: const TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 12,
                            ),
                            decoration: _inputDecoration(
                              cs: cs,
                              isDark: isDark,
                              hintText: 'Custom.Ambiente',
                            ),
                            onChanged: (_) => _syncJsonFromCustomFieldRows(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 5,
                          child: TextField(
                            key: ValueKey('create_wi_cf_val_$i'),
                            controller: _customFieldRows[i].valueController,
                            enabled: !_submitting,
                            style: const TextStyle(fontSize: 12),
                            decoration: _inputDecoration(
                              cs: cs,
                              isDark: isDark,
                              hintText: 'Valor (texto, número o true/false)',
                            ),
                            onChanged: (_) => _syncJsonFromCustomFieldRows(),
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          key: ValueKey('create_wi_cf_remove_$i'),
                          tooltip: 'Quitar campo',
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 16,
                            color: cs.onSurfaceVariant,
                          ),
                          visualDensity: VisualDensity.compact,
                          onPressed: _submitting
                              ? null
                              : () => _removeCustomFieldRow(
                                  _customFieldRows[i].id,
                                ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const ValueKey('create_wi_cf_add_row_btn'),
                      onPressed: _submitting ? null : _addCustomFieldRow,
                      icon: const Icon(Icons.add_rounded, size: 15),
                      label: const Text(
                        'Agregar campo',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 14),
          DevOpsMarkdownEditor(
            key: const ValueKey('create_wi_comment_editor'),
            textFieldKey: const ValueKey('create_wi_comment_field'),
            title: 'Comentario inicial en historial (opcional)',
            referenceName: 'comentario',
            helperText:
                'Soporta Markdown, @menciones, pegar imágenes con Ctrl+V y arrastrar imágenes. Se publicará al crear el Work Item.',
            controller: _comentarioCtrl,
            hintText:
                'Nota opcional para registrar en el historial al crear el Work Item (@ para mencionar)...',
            icon: Icons.comment_outlined,
            startInPreviewWhenNotEmpty: false,
            minLines: 3,
            maxLines: 6,
            onUploadImage: _registerDraftInlineImage,
            localImageResolver: _resolveDraftInlineImage,
            onSearchMentions: _searchMentions,
            suggestedMentions: _localMentionSuggestions,
            mentionTracker: _commentMentionTracker,
          ),
          const SizedBox(height: 14),
          Material(
            color: isDark
                ? cs.surfaceContainerHighest.withValues(alpha: 0.25)
                : cs.surfaceContainerLowest,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(
                color: cs.outlineVariant.withValues(alpha: isDark ? 0.4 : 0.65),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                CheckboxListTile(
                  key: const ValueKey('create_wi_notify_checkbox'),
                  value: _notificarInvolucrados,
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    'Notificar a involucrados al crear el Work Item',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  onChanged: _submitting
                      ? null
                      : (v) {
                          setState(() => _notificarInvolucrados = v ?? true);
                          _hasUserModifiedFields = true;
                          _scheduleDraftSave(immediate: true);
                        },
                ),
                Divider(
                  height: 1,
                  color: cs.outlineVariant.withValues(alpha: 0.4),
                ),
                CheckboxListTile(
                  key: const ValueKey('create_wi_create_local_ticket_checkbox'),
                  value: _createLocalTicket,
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    'Abrir también el editor para crear la ficha local de despliegue',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    'Pre-rellena el #ID y la URL del Work Item recién creado.',
                    style: TextStyle(
                      fontSize: 11,
                      color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                  ),
                  onChanged: _submitting
                      ? null
                      : (v) {
                          setState(() => _createLocalTicket = v ?? false);
                          _hasUserModifiedFields = true;
                          _scheduleDraftSave(immediate: true);
                        },
                ),
              ],
            ),
          ),
          if (_submitError != null) ...[
            const SizedBox(height: 14),
            _buildErrorBanner(_submitError!, cs, isDark),
          ],
        ],
      ),
    );
  }

  Widget _summaryKV(String label, String value, ColorScheme cs) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$label: ',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: cs.onSurfaceVariant,
          ),
        ),
        Text(value, style: TextStyle(fontSize: 11.5, color: cs.onSurface)),
      ],
    );
  }

  Color? _parseHexColor(String? rawHex) {
    if (rawHex == null || rawHex.trim().isEmpty) return null;
    final clean = rawHex.trim().replaceFirst('#', '');
    if (clean.length != 6) return null;
    final val = int.tryParse('FF$clean', radix: 16);
    return val != null ? Color(val) : null;
  }

  Widget _buildFooter(ColorScheme cs, bool isDark) {
    final isFirst = _currentStep == 0;
    final isLast = _currentStep == _steps.length - 1;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.02)
            : cs.surfaceContainerLow.withValues(alpha: 0.5),
        border: Border(
          top: BorderSide(
            color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.55),
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isTight = constraints.maxWidth < 740;
          return Row(
            children: [
              OutlinedButton(
                key: const ValueKey('create_wi_cancel_btn'),
                onPressed: _submitting ? null : () => widget.onClose(),
                style: OutlinedButton.styleFrom(
                  padding: EdgeInsets.symmetric(
                    horizontal: isTight ? 12 : 16,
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
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                ),
              ),
              if (_hasUserModifiedFields || _draftRestored) ...[
                const SizedBox(width: 4),
                Tooltip(
                  message: 'Reiniciar formulario y eliminar borrador guardado',
                  child: IconButton(
                    key: const ValueKey('create_wi_footer_reset_draft_btn'),
                    onPressed: _submitting
                        ? null
                        : () => unawaited(_discardDraft()),
                    icon: Icon(
                      Icons.restart_alt_rounded,
                      size: 17,
                      color: cs.onSurfaceVariant,
                    ),
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    padding: const EdgeInsets.all(6),
                  ),
                ),
              ],
              ValueListenableBuilder<DateTime?>(
                valueListenable: _lastAutoSavedAt,
                builder: (context, savedAt, _) {
                  if (savedAt == null) return const SizedBox.shrink();
                  final savedLabel =
                      'Guardado ${savedAt.hour.toString().padLeft(2, '0')}:${savedAt.minute.toString().padLeft(2, '0')}';
                  return Flexible(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Row(
                        key: const ValueKey('create_wi_autosave_indicator'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.cloud_done_outlined,
                            size: 13,
                            color: Colors.green.shade600,
                          ),
                          if (!isTight) ...[
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                savedLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: cs.onSurfaceVariant.withValues(
                                    alpha: 0.75,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
              const Spacer(),
              if (!isTight) ...[
                Text(
                  'Paso ${_currentStep + 1} de ${_steps.length}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              if (!isFirst) ...[
                OutlinedButton.icon(
                  key: const ValueKey('create_wi_prev_btn'),
                  onPressed: _submitting ? null : _prevStep,
                  icon: const Icon(Icons.arrow_back_rounded, size: 15),
                  label: const Text(
                    'Atrás',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    padding: EdgeInsets.symmetric(
                      horizontal: isTight ? 10 : 14,
                      vertical: 11,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (!isLast)
                FilledButton.icon(
                  key: const ValueKey('create_wi_next_btn'),
                  onPressed: _submitting ? null : _nextStep,
                  icon: const Icon(Icons.arrow_forward_rounded, size: 15),
                  label: const Text(
                    'Siguiente',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: FilledButton.styleFrom(
                    padding: EdgeInsets.symmetric(
                      horizontal: isTight ? 12 : 16,
                      vertical: 11,
                    ),
                    backgroundColor: cs.primary,
                    foregroundColor: cs.onPrimary,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                )
              else
                FilledButton.icon(
                  key: const ValueKey('create_wi_submit_btn'),
                  onPressed: _submitting ? null : _submit,
                  icon: _submitting
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: cs.onPrimary,
                          ),
                        )
                      : const Icon(Icons.add_task_rounded, size: 16),
                  label: Text(
                    _submitting
                        ? (_submitProgressText ?? 'Creando...')
                        : 'Crear Work Item',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: FilledButton.styleFrom(
                    padding: EdgeInsets.symmetric(
                      horizontal: isTight ? 14 : 18,
                      vertical: 11,
                    ),
                    backgroundColor: cs.primary,
                    foregroundColor: cs.onPrimary,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildDraftRestoredBanner(ColorScheme cs, bool isDark) {
    final savedAt = _draftRestoredAt;
    final hh = savedAt != null ? savedAt.hour.toString().padLeft(2, '0') : '';
    final mm = savedAt != null ? savedAt.minute.toString().padLeft(2, '0') : '';
    final parts = <String>[
      if (savedAt != null)
        'Borrador restaurado (guardado a las $hh:$mm)'
      else
        'Borrador restaurado',
    ];
    final extras = <String>[];
    if (_draftInlineImages.isNotEmpty) {
      extras.add(
        '${_draftInlineImages.length} ${_draftInlineImages.length == 1 ? 'imagen' : 'imágenes'}',
      );
    }
    if (_pendingAttachments.isNotEmpty) {
      extras.add(
        '${_pendingAttachments.length} ${_pendingAttachments.length == 1 ? 'adjunto' : 'adjuntos'}',
      );
    }
    if (extras.isNotEmpty) {
      parts.add(extras.join(' y '));
    }
    if (_draftMissingBinaries > 0) {
      parts.add(
        '$_draftMissingBinaries ${_draftMissingBinaries == 1 ? 'archivo no encontrado en disco' : 'archivos no encontrados en disco'}',
      );
    }

    final accent = _draftMissingBinaries > 0
        ? Colors.amber.shade700
        : const Color(0xFF0078D4);

    return Container(
      key: const ValueKey('create_wi_draft_banner'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.16 : 0.08),
        border: Border(
          bottom: BorderSide(
            color: accent.withValues(alpha: isDark ? 0.35 : 0.24),
          ),
        ),
      ),
      child: Row(
        children: [
          Icon(
            _draftMissingBinaries > 0
                ? Icons.warning_amber_rounded
                : Icons.restore_rounded,
            size: 16,
            color: accent,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              parts.join(' · '),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: cs.onSurface,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            key: const ValueKey('create_wi_discard_draft_btn'),
            onPressed: _submitting ? null : () => unawaited(_discardDraft()),
            icon: const Icon(Icons.delete_outline_rounded, size: 15),
            label: const Text(
              'Descartar borrador',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            style: TextButton.styleFrom(
              foregroundColor: cs.error,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          const SizedBox(width: 2),
          IconButton(
            tooltip: 'Ocultar aviso',
            icon: Icon(
              Icons.close_rounded,
              size: 15,
              color: cs.onSurfaceVariant,
            ),
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(),
            onPressed: () => setState(() => _draftRestored = false),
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

    Widget stepBody;
    switch (_currentStep) {
      case 0:
        stepBody = _buildStep1(cs, isDark);
        break;
      case 1:
        stepBody = _buildStep2(cs, isDark);
        break;
      case 2:
        stepBody = _buildStep3(cs, isDark);
        break;
      case 3:
        stepBody = _buildStepAttachments(cs, isDark);
        break;
      default:
        stepBody = _buildStep5(cs, isDark);
        break;
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () {
          if (!_submitting && _currentStep < _steps.length - 1) {
            _nextStep();
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () {
          if (!_submitting && _currentStep > 0) {
            _prevStep();
          }
        },
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () {
          if (_submitting) return;
          if (_currentStep < _steps.length - 1) {
            _nextStep();
          } else {
            unawaited(_submit());
          }
        },
      },
      child: QuickActionFloatingWindowShell(
        title: 'Nuevo Work Item en Azure DevOps',
        subtitle: 'Asistente guiado · ${_steps[_currentStep].subtitle}',
        minimizedTitle: 'Nuevo Work Item',
        minimizedBadge: 'Paso ${_currentStep + 1}/${_steps.length}',
        icon: Icons.add_circle_outline_rounded,
        accentColor: const Color(0xFF0078D4),
        initialWidth: 820,
        initialHeight: 640,
        minWidth: 640,
        minHeight: 480,
        canClose: !_submitting,
        onClose: () => widget.onClose(),
        child: Column(
          children: [
            _buildStepperHeader(cs, isDark),
            TweenAnimationBuilder<double>(
              key: const ValueKey('create_wi_progress_bar'),
              tween: Tween<double>(end: (_currentStep + 1) / _steps.length),
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              builder: (context, value, _) {
                return LinearProgressIndicator(
                  value: value,
                  minHeight: 2.5,
                  backgroundColor: cs.primary.withValues(alpha: 0.10),
                  color: cs.primary,
                );
              },
            ),
            if (_draftRestored) _buildDraftRestoredBanner(cs, isDark),
            Expanded(
              child: RepaintBoundary(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  transitionBuilder: (child, animation) {
                    final isIncoming =
                        child.key == ValueKey('create_wi_step_$_currentStep');
                    final beginDx = isIncoming
                        ? (_stepDirection >= 0 ? 0.04 : -0.04)
                        : (_stepDirection >= 0 ? -0.04 : 0.04);
                    return FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: Offset(beginDx, 0),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    );
                  },
                  child: stepBody,
                ),
              ),
            ),
            _buildFooter(cs, isDark),
          ],
        ),
      ),
    );
  }
}

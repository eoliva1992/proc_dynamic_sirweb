import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/azure_devops_models.dart';
import '../../services/azure_devops_auth_service.dart';
import '../../services/azure_devops_service.dart';
import '../app_toast.dart';
import '../floating_window.dart' show showFloatingWindowResult;
import 'azure_devops_auth_dialog.dart';
import 'azure_devops_quick_action_dialogs.dart'
    show QuickActionFloatingWindowShell;
import 'devops_markdown_editor.dart';
import 'devops_markdown_view.dart';
import 'devops_project_selector.dart';

/// Abre una ventana flotante guiada (wizard de 4 pasos) para crear un nuevo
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
      subtitle: 'Detalle Markdown y padre',
      icon: Icons.description_outlined,
    ),
    _WizardStepMeta(
      shortTitle: 'Clasificación',
      subtitle: 'Asignado, prioridad y rutas',
      icon: Icons.tune_rounded,
    ),
    _WizardStepMeta(
      shortTitle: 'Confirmación',
      subtitle: 'Avanzado, resumen y creación',
      icon: Icons.rocket_launch_outlined,
    ),
  ];

  static const List<({int value, String label, Color color})> _priorityOptions =
      [
        (value: 1, label: '1 · Crítica', color: Colors.red),
        (value: 2, label: '2 · Alta', color: Colors.deepOrange),
        (value: 3, label: '3 · Media', color: Colors.amber),
        (value: 4, label: '4 · Baja', color: Colors.blueGrey),
      ];

  int _currentStep = 0;

  // Paso 1
  String _selectedProject = 'SirWeb';
  List<AzureDevOpsProjectOption> _availableProjects = const [];
  bool _loadingProjects = false;
  late List<AzureDevOpsWorkItemTypeOption> _workItemTypes;
  late String _selectedWorkItemType;
  bool _loadingTypes = false;
  bool _typesLoadedFromServer = false;
  final TextEditingController _titleCtrl = TextEditingController();
  String? _selectedInitialState;
  List<AzureDevOpsWorkItemStateOption> _availableStates = const [];
  bool _loadingStates = false;
  String? _step1Error;

  // Paso 2
  final TextEditingController _descriptionCtrl = TextEditingController();
  final TextEditingController _parentIdCtrl = TextEditingController();
  String? _step2Error;

  // Paso 3
  final TextEditingController _assignedToCtrl = TextEditingController();
  final TextEditingController _tagsCtrl = TextEditingController();
  final TextEditingController _iterationCtrl = TextEditingController();
  final TextEditingController _areaCtrl = TextEditingController();
  int? _selectedPriority = 2;

  // Paso 4
  final TextEditingController _customFieldsCtrl = TextEditingController();
  final TextEditingController _comentarioCtrl = TextEditingController();
  bool _notificarInvolucrados = true;
  bool _createLocalTicket = false;
  String? _customFieldsError;
  String? _submitError;
  bool _submitting = false;

  final MenuController _typeMenuController = MenuController();
  final MenuController _stateMenuController = MenuController();

  @override
  void initState() {
    super.initState();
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

    if (widget.initialProject != null &&
        widget.initialProject!.trim().isNotEmpty) {
      _selectedProject = widget.initialProject!.trim();
    }
    if (widget.availableProjects != null &&
        widget.availableProjects!.isNotEmpty) {
      _availableProjects = List<AzureDevOpsProjectOption>.from(
        widget.availableProjects!,
      );
    }
    if (widget.initialAssignedTo != null &&
        widget.initialAssignedTo!.trim().isNotEmpty) {
      _assignedToCtrl.text = widget.initialAssignedTo!.trim();
    }
    if (widget.initialIterationPath != null &&
        widget.initialIterationPath!.trim().isNotEmpty) {
      _iterationCtrl.text = widget.initialIterationPath!.trim();
    }
    if (widget.initialAreaPath != null &&
        widget.initialAreaPath!.trim().isNotEmpty) {
      _areaCtrl.text = widget.initialAreaPath!.trim();
    }
    if (widget.initialTag != null && widget.initialTag!.trim().isNotEmpty) {
      _tagsCtrl.text = widget.initialTag!.trim();
    }

    unawaited(_initCatalogs());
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
    await Future.wait([
      if (_availableProjects.isEmpty) _loadProjects(),
      _loadWorkItemTypes(),
    ]);
    if (!mounted) return;
    await _loadStatesForCurrentType();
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

  Future<void> _loadWorkItemTypes({bool forceRefresh = false}) async {
    if (mounted) {
      setState(() => _loadingTypes = true);
    }
    try {
      final serverTypes = await AzureDevOpsService.instance.getWorkItemTypes(
        project: _effectiveProject,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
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
          _typesLoadedFromServer = false;
          _loadingTypes = false;
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _typesLoadedFromServer = false;
        _loadingTypes = false;
      });
    }
  }

  Future<void> _reloadCatalogsForProject({bool forceRefresh = false}) async {
    await _loadWorkItemTypes(forceRefresh: forceRefresh);
    if (!mounted) return;
    await _loadStatesForCurrentType();
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _descriptionCtrl.dispose();
    _parentIdCtrl.dispose();
    _assignedToCtrl.dispose();
    _tagsCtrl.dispose();
    _iterationCtrl.dispose();
    _areaCtrl.dispose();
    _customFieldsCtrl.dispose();
    _comentarioCtrl.dispose();
    super.dispose();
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

  Future<void> _loadStatesForCurrentType() async {
    final type = _effectiveWorkItemType;
    if (type.isEmpty) {
      if (mounted) {
        setState(() {
          _availableStates = const [];
          _loadingStates = false;
        });
      }
      return;
    }

    // Si el endpoint `/workitem-types` ya devolvió los estados válidos para
    // este tipo, los usamos directamente evitando un round-trip adicional.
    final embeddedStates = _selectedTypeOption?.states ?? const [];
    if (embeddedStates.isNotEmpty) {
      if (!mounted) return;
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

    if (mounted) {
      setState(() => _loadingStates = true);
    }
    try {
      final states = await AzureDevOpsService.instance.getWorkItemStates(
        workItemTypes: type,
        project: _effectiveProject,
      );
      if (!mounted) return;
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
      if (!mounted) return;
      setState(() {
        _availableStates = const [];
        _loadingStates = false;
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
        return false;
      }
      setState(() => _step2Error = null);
      return true;
    }

    if (step == 3) {
      if (_customFieldsCtrl.text.trim().isNotEmpty) {
        final parsed = _parseCustomFields(updateError: true);
        if (parsed == null) return false;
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
      setState(() => _currentStep = target);
      return;
    }
    for (int s = _currentStep; s < target; s++) {
      if (!_validateStep(s)) {
        setState(() => _currentStep = s);
        return;
      }
    }
    setState(() => _currentStep = target);
  }

  void _nextStep() {
    if (_submitting) return;
    if (!_validateStep(_currentStep)) return;
    if (_currentStep < _steps.length - 1) {
      setState(() => _currentStep++);
    }
  }

  void _prevStep() {
    if (_submitting) return;
    if (_currentStep > 0) {
      setState(() => _currentStep--);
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
    if (!_validateStep(3)) {
      setState(() => _currentStep = 3);
      return;
    }

    final customFields = _parseCustomFields();
    final parentId = _parseParentId();
    final rawDesc = _descriptionCtrl.text.trim();
    final htmlDesc = rawDesc.isEmpty ? null : markdownToDevOpsHtml(rawDesc);

    final request = AzureDevOpsCreateWorkItemRequest(
      workItemType: _effectiveWorkItemType,
      title: _titleCtrl.text.trim(),
      project: _effectiveProject,
      description: htmlDesc,
      asignadoA: _assignedToCtrl.text.trim().isEmpty
          ? null
          : _assignedToCtrl.text.trim(),
      estadoInicial: _selectedInitialState,
      prioridad: _selectedPriority,
      tags: _parseTags(),
      iterationPath: _iterationCtrl.text.trim().isEmpty
          ? null
          : _iterationCtrl.text.trim(),
      areaPath: _areaCtrl.text.trim().isEmpty ? null : _areaCtrl.text.trim(),
      parentWorkItemId: (parentId != null && parentId > 0) ? parentId : null,
      camposAdicionalesJson: customFields,
      comentario: _comentarioCtrl.text.trim().isEmpty
          ? null
          : _comentarioCtrl.text.trim(),
      notificarInvolucrados: _notificarInvolucrados,
    );

    setState(() {
      _submitting = true;
      _submitError = null;
    });

    bool retryAfterAuth = false;
    try {
      final created = await AzureDevOpsService.instance.crearWorkItem(request);
      if (!mounted) return;
      widget.onClose(
        AzureDevOpsCreateWorkItemResult(
          workItem: created,
          createLocalTicket: _createLocalTicket,
        ),
      );
      return;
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
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }

    if (retryAfterAuth && mounted) {
      await _submit();
    }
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
          Text(
            text.toUpperCase(),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: cs.onSurfaceVariant,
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
            const Spacer(),
            Text(
              badge,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w500,
                color: cs.onSurfaceVariant.withValues(alpha: 0.75),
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
                      color: i == _currentStep
                          ? cs.primary.withValues(alpha: 0.65)
                          : Colors.transparent,
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: i < _currentStep
                              ? Colors.green.shade600
                              : (i == _currentStep
                                    ? cs.primary
                                    : cs.surfaceContainerHighest),
                        ),
                        alignment: Alignment.center,
                        child: i < _currentStep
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
                              ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _steps[i].shortTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: i == _currentStep
                                    ? FontWeight.w700
                                    : FontWeight.w600,
                                color: i == _currentStep
                                    ? cs.primary
                                    : cs.onSurface,
                              ),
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
                  onChanged: (project) {
                    setState(() {
                      _selectedProject = project;
                      _selectedInitialState = null;
                    });
                    unawaited(_reloadCatalogsForProject(forceRefresh: true));
                  },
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
                            _step1Error = null;
                          });
                          unawaited(_loadStatesForCurrentType());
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
                                color: selectedAccent,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _selectedWorkItemType,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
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
                : 'Opcional (por defecto de Azure DevOps)',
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
    return SingleChildScrollView(
      key: const ValueKey('create_wi_step_1'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DevOpsMarkdownEditor(
            title: 'Descripción',
            referenceName: 'System.Description',
            helperText:
                'Puedes escribir en Markdown; al crear el Work Item se convertirá automáticamente a HTML compatible con Azure DevOps.',
            controller: _descriptionCtrl,
            hintText:
                'Describe el contexto, pasos de reproducción, alcance funcional o criterios técnicos...',
            icon: Icons.description_outlined,
            startInPreviewWhenNotEmpty: false,
            minLines: 7,
            maxLines: 12,
          ),
          const SizedBox(height: 16),
          _buildFieldLabel(
            'Work Item padre (opcional)',
            cs,
            badge: 'Relación Hierarchy-Reverse',
          ),
          TextField(
            key: const ValueKey('create_wi_parent_field'),
            controller: _parentIdCtrl,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9#]')),
            ],
            decoration: _inputDecoration(
              cs: cs,
              isDark: isDark,
              hintText: 'Ej: 339737 (dejar vacío si no tiene padre)',
              prefixIcon: Icons.account_tree_outlined,
            ),
            onChanged: (_) {
              if (_step2Error != null) setState(() => _step2Error = null);
            },
          ),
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
          const SizedBox(height: 16),
          _buildFieldLabel('Prioridad', cs, badge: '1 = más alta'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final opt in _priorityOptions)
                ChoiceChip(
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
                    });
                  },
                ),
            ],
          ),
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
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: isDark ? 0.2 : 0.1),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: cs.primary.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      tag,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: cs.primary,
                      ),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          Row(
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
                    ),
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
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── PASO 4: Avanzado, Resumen y Confirmación ─────────────────────────────

  Widget _buildStep4(ColorScheme cs, bool isDark) {
    final tags = _parseTags();
    final parentId = _parseParentId();
    return SingleChildScrollView(
      key: const ValueKey('create_wi_step_3'),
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
                    if (_selectedPriority != null)
                      _summaryKV('Prioridad', '$_selectedPriority', cs),
                    if (parentId != null && parentId > 0)
                      _summaryKV('Padre', '#$parentId', cs),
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
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _buildFieldLabel(
            'Campos personalizados JSON (opcional)',
            cs,
            badge: 'camposAdicionalesJson',
          ),
          TextField(
            key: const ValueKey('create_wi_custom_fields_field'),
            controller: _customFieldsCtrl,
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
          ),
          const SizedBox(height: 14),
          _buildFieldLabel(
            'Comentario inicial en historial (opcional)',
            cs,
            badge: 'comentario',
          ),
          TextField(
            key: const ValueKey('create_wi_comment_field'),
            controller: _comentarioCtrl,
            minLines: 2,
            maxLines: 4,
            style: TextStyle(fontSize: 12.5, color: cs.onSurface),
            decoration: _inputDecoration(
              cs: cs,
              isDark: isDark,
              hintText:
                  'Nota opcional para registrar en el historial al crear el Work Item',
              prefixIcon: Icons.comment_outlined,
            ),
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
                      : (v) =>
                            setState(() => _notificarInvolucrados = v ?? true),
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
                      : (v) => setState(() => _createLocalTicket = v ?? false),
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
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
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
      child: Row(
        children: [
          OutlinedButton(
            key: const ValueKey('create_wi_cancel_btn'),
            onPressed: _submitting ? null : () => widget.onClose(),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              foregroundColor: cs.onSurfaceVariant,
              side: BorderSide(
                color: cs.outlineVariant.withValues(alpha: isDark ? 0.5 : 0.8),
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
          const Spacer(),
          Text(
            'Paso ${_currentStep + 1} de ${_steps.length}',
            style: TextStyle(
              fontSize: 11.5,
              color: cs.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
          const SizedBox(width: 12),
          if (!isFirst) ...[
            OutlinedButton.icon(
              key: const ValueKey('create_wi_prev_btn'),
              onPressed: _submitting ? null : _prevStep,
              icon: const Icon(Icons.arrow_back_rounded, size: 15),
              label: const Text(
                'Atrás',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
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
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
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
                _submitting ? 'Creando...' : 'Crear Work Item',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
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
      default:
        stepBody = _buildStep4(cs, isDark);
        break;
    }

    return QuickActionFloatingWindowShell(
      title: 'Nuevo Work Item en Azure DevOps',
      subtitle: 'Asistente guiado · ${_steps[_currentStep].subtitle}',
      minimizedTitle: 'Nuevo Work Item',
      minimizedBadge: 'Paso ${_currentStep + 1}/${_steps.length}',
      icon: Icons.add_circle_outline_rounded,
      accentColor: const Color(0xFF0078D4),
      initialWidth: 740,
      initialHeight: 620,
      minWidth: 560,
      minHeight: 480,
      canClose: !_submitting,
      onClose: () => widget.onClose(),
      child: Column(
        children: [
          _buildStepperHeader(cs, isDark),
          Expanded(child: stepBody),
          _buildFooter(cs, isDark),
        ],
      ),
    );
  }
}

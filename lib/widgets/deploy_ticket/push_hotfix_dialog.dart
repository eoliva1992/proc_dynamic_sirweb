import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/deploy_ticket.dart';
import '../../models/reverse_sql_config.dart';
import '../../providers/procedimientos_provider.dart';
import '../../services/app_log.dart';
import '../../services/backup_service.dart';
import '../../services/deploy_ticket_exporter_service.dart';
import '../../services/deploy_ticket_service.dart';
import '../../services/git_repository_config_service.dart';
import '../../services/git_service.dart';
import '../../services/sirweb_service.dart';
import '../app_toast.dart';
import '../constellation_background.dart';
import '../floating_window.dart' show showFloatingDialog;
import '../git_repository_config_dialog.dart';
import 'create_hotfix_branch_dialog.dart';
import 'git_auth_recovery_dialog.dart';
import 'git_terminal_console.dart';
import 'script_code_editor_dialog.dart';

/// Diálogo interactivo para:
/// 1. Generar los scripts SQL directamente en `rutaDirectorioLocal` (sin `.xlsx` y sin `paseambientescript`).
/// 2. Confirmar commit y push de la rama hotfix al repositorio remoto con autorización.
/// 3. Actualizar el ticket en el backend guardando el enlace/referencia del hotfix.
class PushHotfixDialog extends StatefulWidget {
  final DeployTicket ticket;
  final void Function([DeployTicket? result])? onClose;

  /// Callback opcional para cargar ramas disponibles (inyectable en pruebas).
  final Future<List<GitBranchOption>> Function(
    String localPath, {
    bool fetchRemote,
  })?
  branchesLoader;

  /// Callback opcional para ejecutar `git pull` sobre una rama (inyectable en pruebas).
  final Future<GitCommandResult> Function(String localPath, String branchName)?
  branchPuller;

  /// Callback opcional para abrir el flujo de creación de nueva rama hotfix
  /// (inyectable en pruebas; por defecto abre `CreateHotfixBranchDialog`).
  final Future<DeployTicket?> Function(
    BuildContext context,
    DeployTicket ticket,
  )?
  onCreateHotfixBranch;

  /// Permite iniciar el diálogo en estado completado (útil para pruebas de UI).
  final bool initiallyCompleted;

  const PushHotfixDialog({
    super.key,
    required this.ticket,
    this.onClose,
    this.branchesLoader,
    this.branchPuller,
    this.onCreateHotfixBranch,
    this.initiallyCompleted = false,
  });

  /// Muestra el modal usando `showFloatingDialog` para asegurar que quede por encima
  /// de la ventana flotante de tickets.
  static Future<DeployTicket?> show(
    BuildContext context, {
    required DeployTicket ticket,
  }) {
    return showFloatingDialog<DeployTicket>(
      context,
      (ctx, close) => PushHotfixDialog(ticket: ticket, onClose: close),
      barrierDismissible: false,
    );
  }

  /// Devuelve el YAML a previsualizar para un artefacto RSQL.
  ///
  /// Cuando [splitPart] (1-based) está presente, filtra la configuración para
  /// incluir únicamente las tablas del `fileGroups[splitPart - 1]`
  /// correspondiente a esa parte.
  static String buildRsqlPreviewYaml(String rawYaml, {int? splitPart}) {
    if (splitPart == null || rawYaml.trim().isEmpty) {
      return rawYaml;
    }
    try {
      final config = ReverseSqlConfig.parseYaml(rawYaml);
      final groups = config.fileGroups;
      final idx = splitPart - 1;
      if (idx >= 0 && idx < groups.length) {
        return ReverseSqlConfig(tables: groups[idx]).toYaml();
      }
    } catch (_) {
      // Si el YAML no es parseable, conservar el contenido original.
    }
    return rawYaml;
  }

  /// Comprueba si un archivo `.sql` exportado coincide exactamente con el
  /// artefacto RSQL [artifactName] y, en su caso, con la parte [splitPart].
  ///
  /// Convención del exportador:
  /// `NN-USUARIO-{cleanBaseName}ReverseDDMMYYYY[P{N}]-YYYYMMDD-V{ver}.sql`
  static bool matchesExportedRsqlFile(
    String fileName, {
    required String artifactName,
    int? splitPart,
  }) {
    final cleanBase = DeployTicketExporterService.cleanReverseSqlBaseName(
      artifactName,
    );
    if (cleanBase.isEmpty) return false;
    final escapedBase = RegExp.escape(cleanBase.toLowerCase());
    final lower = fileName.trim().toLowerCase();

    final pattern = (splitPart != null && splitPart > 1)
        ? RegExp('-${escapedBase}reverse\\d{8}p$splitPart-\\d{8}-v\\d+\\.sql\$')
        : RegExp('-${escapedBase}reverse\\d{8}-\\d{8}-v\\d+\\.sql\$');
    return pattern.hasMatch(lower);
  }

  @override
  State<PushHotfixDialog> createState() => _PushHotfixDialogState();
}

class _PushHotfixDialogState extends State<PushHotfixDialog> {
  late TextEditingController _commitMsgCtrl;
  String _currentBranch = '';
  String? _checkedOutBranch;
  List<GitBranchOption> _availableBranches = const [];
  bool _loadingBranches = false;
  bool _pullingBranch = false;
  String? _branchesError;
  String _remoteUrl = '';
  String _localPath = '';
  bool _isTicketOverride = false;
  GitAuthType _authType = GitAuthType.token;
  String _username = '';
  String _token = '';

  bool _loading = true;
  bool _executing = false;
  bool _completed = false;
  DeployTicket? _completedTicket;
  String? _successMessage;
  String? _publishDirPath;
  String _stepStatus = '';
  String? _errorMessage;
  bool _isAuthError = false;
  bool _cancelRequested = false;
  GitCancelToken? _activeGitCancelToken;

  bool get _isBusy => _executing || _pullingBranch;

  bool get _hasValidTargetBranch {
    final branch = _currentBranch.trim();
    return branch.isNotEmpty && !GitService.isProtectedBranch(branch);
  }

  HotfixBranchTicketCheck get _branchTicketCheck =>
      GitService.evaluateHotfixBranchForTicket(
        branchName: _currentBranch,
        numeroSolicitud: widget.ticket.numeroSolicitud,
      );

  final List<GitCommandLog> _commandLogs = [];
  List<ExportedDeployFile> _exportedFiles = [];
  late final List<_ArtifactItem> _allArtifacts;
  final Set<String> _selectedArtifactKeys = {};
  bool _saveExclusionsToTicket = false;

  @override
  void initState() {
    super.initState();
    final defaultCommit =
        'hotfix: pase #${widget.ticket.numeroSolicitud} (${widget.ticket.tipoSolicitud})';
    _commitMsgCtrl = TextEditingController(text: defaultCommit);
    _allArtifacts = _collectArtifacts();
    _selectedArtifactKeys.addAll(
      _allArtifacts
          .where((a) => !a.initiallyExcluded)
          .map((a) => a.selectionKey),
    );
    if (widget.initiallyCompleted) {
      _completed = true;
      _completedTicket = widget.ticket;
      _successMessage = 'Push realizado con éxito.';
    }
    _initContext();
  }

  @override
  void dispose() {
    _cancelRequested = true;
    _activeGitCancelToken?.cancel();
    _activeGitCancelToken = null;
    _commitMsgCtrl.dispose();
    super.dispose();
  }

  GitCancelToken _startGitCancelToken() {
    _activeGitCancelToken?.cancel();
    final token = GitCancelToken();
    _activeGitCancelToken = token;
    _cancelRequested = false;
    return token;
  }

  void _releaseGitCancelToken(GitCancelToken token) {
    if (identical(_activeGitCancelToken, token)) {
      _activeGitCancelToken = null;
    }
  }

  void _handleCancelOrClose() {
    if (_isBusy || _loadingBranches) {
      _cancelRequested = true;
      _activeGitCancelToken?.cancel();
      _activeGitCancelToken = null;
      if (mounted) {
        setState(() {
          _executing = false;
          _pullingBranch = false;
          _loadingBranches = false;
          _stepStatus = '';
        });
      }
    }
    _closeDialog(_completedTicket);
  }

  void _closeDialog([DeployTicket? result]) {
    if (widget.onClose != null) {
      widget.onClose!(result);
    } else {
      Navigator.of(context).maybePop(result);
    }
  }

  Future<String?> _resolvePublishDirPath() async {
    final current = _publishDirPath?.trim() ?? '';
    if (current.isNotEmpty) return current;

    final ticketExportRoot = await DeployTicketExporterService.getExportRootDir(
      ticket: widget.ticket,
      includeGlobalFallback: false,
    );
    final basePublishRoot =
        (ticketExportRoot != null &&
            ticketExportRoot.trim().isNotEmpty &&
            Directory(ticketExportRoot.trim()).existsSync())
        ? ticketExportRoot.trim()
        : _localPath.trim();
    if (basePublishRoot.isEmpty) return null;
    return '$basePublishRoot${Platform.pathSeparator}publish';
  }

  Future<void> _openPublishFolder() async {
    final publishPath = await _resolvePublishDirPath();
    if (publishPath == null || publishPath.isEmpty) {
      AppToast.warning(
        'No se ha configurado una carpeta base para la carpeta publish/.',
      );
      return;
    }

    final dir = Directory(publishPath);
    if (!dir.existsSync()) {
      AppToast.warning(
        'La carpeta publish/ aún no existe en disco: $publishPath',
      );
      return;
    }

    final opened = await BackupService.openFolderInExplorer(publishPath);
    if (!opened) {
      AppToast.error('No se pudo abrir la carpeta publish/: $publishPath');
    }
  }

  String _pickDefaultBranch({
    required List<GitBranchOption> branches,
    String? preferredBranch,
    String? checkedOutBranch,
  }) {
    final availableNames = branches.map((b) => b.name).toSet();

    // 1. Conservar selección previa si sigue disponible
    if (preferredBranch != null &&
        preferredBranch.trim().isNotEmpty &&
        availableNames.contains(preferredBranch.trim())) {
      return preferredBranch.trim();
    }

    // 2. Rama actualmente chequeada (si no fue excluida por ser master/main)
    final currentOption = branches.where((b) => b.isCurrent).firstOrNull;
    if (currentOption != null) {
      return currentOption.name;
    }
    if (checkedOutBranch != null &&
        checkedOutBranch.trim().isNotEmpty &&
        availableNames.contains(checkedOutBranch.trim())) {
      return checkedOutBranch.trim();
    }

    // 3. Rama hotfix sugerida del ticket si existe en el repositorio
    final suggested = GitService.formatHotfixBranchName(
      numeroSolicitud: widget.ticket.numeroSolicitud,
    );
    if (availableNames.contains(suggested)) {
      return suggested;
    }

    // 4. Sin selección (fuerza elección explícita cuando el repo está en master/main)
    return '';
  }

  Future<
    ({List<GitBranchOption> branches, String? checkedOutBranch, String? error})
  >
  _fetchBranchCatalog({
    required String localPath,
    required String remoteUrl,
    required GitAuthType authType,
    required String username,
    required String token,
    required bool fetchRemote,
  }) async {
    if (widget.branchesLoader != null) {
      try {
        final raw = await widget.branchesLoader!(
          localPath,
          fetchRemote: fetchRemote,
        );
        final filtered = raw
            .where((b) => !GitService.isProtectedBranch(b.name))
            .toList();
        final current = raw.where((b) => b.isCurrent).firstOrNull?.name;
        return (branches: filtered, checkedOutBranch: current, error: null);
      } catch (e) {
        return (
          branches: const <GitBranchOption>[],
          checkedOutBranch: null,
          error: e.toString(),
        );
      }
    }

    if (localPath.isEmpty || !Directory(localPath).existsSync()) {
      return (
        branches: const <GitBranchOption>[],
        checkedOutBranch: null,
        error: null,
      );
    }

    final git = GitService(
      workingDirectory: localPath,
      onCommandLog: fetchRemote
          ? (log) {
              if (mounted) {
                setState(() => _commandLogs.add(log));
              }
            }
          : null,
    );

    String? fetchError;
    if (fetchRemote) {
      final fetchRes = await git.fetch(
        remoteUrl: remoteUrl,
        authType: authType,
        username: username,
        token: token,
      );
      if (!fetchRes.isSuccess) {
        final detail = fetchRes.output.isNotEmpty
            ? fetchRes.output
            : fetchRes.stderr;
        fetchError = GitService.cleanRemoteErrorMessage(detail);
      }
    }

    final checkedOut = await git.getCurrentBranch();
    final branches = await git.listAvailableBranches(excludeProtected: true);
    return (
      branches: branches,
      checkedOutBranch: checkedOut,
      error: fetchError,
    );
  }

  Future<void> _initContext() async {
    final configService = GitRepositoryConfigService();
    final config = await configService.getConfig();
    final resolved = await configService.resolveEffectiveLocalRepo(
      widget.ticket,
    );

    final remote = widget.ticket.rutaRepositorio?.trim().isNotEmpty == true
        ? widget.ticket.rutaRepositorio!.trim()
        : config.rutaRepositorio;

    final local = resolved.path;

    final catalog = await _fetchBranchCatalog(
      localPath: local,
      remoteUrl: remote,
      authType: config.authType,
      username: config.gitUsername,
      token: config.personalAccessToken,
      fetchRemote: false,
    );

    // Si hay repositorio válido o loader inyectado, usar las ramas disponibles.
    // Si no hay repo configurado (ni loader), mantener fallback sugerido para vista previa.
    final hasRepoContext =
        widget.branchesLoader != null ||
        (local.isNotEmpty && Directory(local).existsSync());
    final selectedBranch = hasRepoContext
        ? _pickDefaultBranch(
            branches: catalog.branches,
            checkedOutBranch: catalog.checkedOutBranch,
          )
        : GitService.formatHotfixBranchName(
            numeroSolicitud: widget.ticket.numeroSolicitud,
          );

    if (!mounted) return;
    setState(() {
      _remoteUrl = remote;
      _localPath = local;
      _isTicketOverride = resolved.isTicketOverride;
      _checkedOutBranch = catalog.checkedOutBranch;
      _availableBranches = catalog.branches;
      _branchesError = catalog.error;
      _currentBranch = selectedBranch;
      _authType = config.authType;
      _username = config.gitUsername;
      _token = config.personalAccessToken;
      _loading = false;
    });
  }

  Future<void> _refreshBranches({bool fetchRemote = true}) async {
    if (_loadingBranches || _isBusy) return;
    setState(() {
      _loadingBranches = true;
      _branchesError = null;
    });

    try {
      final previousSelection = _currentBranch;
      final catalog = await _fetchBranchCatalog(
        localPath: _localPath,
        remoteUrl: _remoteUrl,
        authType: _authType,
        username: _username,
        token: _token,
        fetchRemote: fetchRemote,
      );

      if (!mounted || _cancelRequested) return;
      final nextBranch = _pickDefaultBranch(
        branches: catalog.branches,
        preferredBranch: previousSelection,
        checkedOutBranch: catalog.checkedOutBranch,
      );

      setState(() {
        _checkedOutBranch = catalog.checkedOutBranch;
        _availableBranches = catalog.branches;
        _branchesError = catalog.error;
        _currentBranch = nextBranch;
      });

      if (catalog.error != null) {
        AppToast.warning('No se pudo actualizar remoto: ${catalog.error}');
      } else if (fetchRemote) {
        AppToast.success(
          'Ramas actualizadas (${catalog.branches.length} disponible${catalog.branches.length == 1 ? '' : 's'})',
        );
      }
    } catch (e) {
      if (mounted && !_cancelRequested) {
        setState(() {
          _branchesError = e.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted && _loadingBranches) {
        setState(() => _loadingBranches = false);
      }
    }
  }

  Future<void> _openCreateHotfixBranchFlow() async {
    if (_isBusy || _loadingBranches) return;

    final updatedTicket = widget.onCreateHotfixBranch != null
        ? await widget.onCreateHotfixBranch!(context, widget.ticket)
        : await CreateHotfixBranchDialog.show(
            context,
            ticket: widget.ticket,
            allowPushStep: false,
          );

    if (!mounted || updatedTicket == null) return;

    setState(() {
      _loadingBranches = true;
      _branchesError = null;
    });

    try {
      final configService = GitRepositoryConfigService();
      final config = await configService.getConfig();
      final resolved = await configService.resolveEffectiveLocalRepo(
        updatedTicket,
      );

      final nextRemote =
          updatedTicket.rutaRepositorio?.trim().isNotEmpty == true
          ? updatedTicket.rutaRepositorio!.trim()
          : config.rutaRepositorio;
      final nextLocal = resolved.path.isNotEmpty ? resolved.path : _localPath;

      final catalog = await _fetchBranchCatalog(
        localPath: nextLocal,
        remoteUrl: nextRemote,
        authType: config.authType,
        username: config.gitUsername,
        token: config.personalAccessToken,
        fetchRemote: false,
      );

      if (!mounted || _cancelRequested) return;
      final nextBranch = _pickDefaultBranch(
        branches: catalog.branches,
        checkedOutBranch: catalog.checkedOutBranch,
      );

      setState(() {
        _remoteUrl = nextRemote;
        _localPath = nextLocal;
        _isTicketOverride = resolved.isTicketOverride;
        _authType = config.authType;
        _username = config.gitUsername;
        _token = config.personalAccessToken;
        _checkedOutBranch = catalog.checkedOutBranch;
        _availableBranches = catalog.branches;
        _branchesError = catalog.error;
        if (nextBranch.isNotEmpty) {
          _currentBranch = nextBranch;
        }
        _errorMessage = null;
      });
    } catch (e) {
      if (mounted && !_cancelRequested) {
        setState(() {
          _branchesError = e.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted && _loadingBranches) {
        setState(() => _loadingBranches = false);
      }
    }
  }

  Future<_WrongBranchAction?> _confirmPushOnOtherTicketBranch(
    HotfixBranchTicketCheck check,
  ) {
    return showFloatingDialog<_WrongBranchAction>(
      context,
      (ctx, close) => _WrongHotfixBranchDialog(
        check: check,
        ticketNumeroSolicitud: widget.ticket.numeroSolicitud,
        onClose: close,
      ),
      barrierDismissible: false,
    );
  }

  Future<void> _pullSelectedBranch() async {
    if (_isBusy || _loadingBranches) return;
    final targetBranch = _currentBranch.trim();
    if (targetBranch.isEmpty || GitService.isProtectedBranch(targetBranch)) {
      AppToast.warning('Selecciona una rama válida antes de hacer pull');
      return;
    }

    if (widget.branchPuller == null) {
      if (_localPath.isEmpty || !Directory(_localPath).existsSync()) {
        AppToast.error(
          'La ruta del repositorio Git local no está configurada o no existe en disco',
        );
        return;
      }
      if (!GitService.hasDotGitSync(_localPath)) {
        AppToast.error(
          'La carpeta configurada no contiene un repositorio Git (.git)',
        );
        return;
      }
    }

    final cancelToken = _startGitCancelToken();
    setState(() {
      _pullingBranch = true;
      _errorMessage = null;
      _isAuthError = false;
      _stepStatus = 'Actualizando rama $targetBranch (git pull)...';
    });

    try {
      GitCommandResult pullRes;
      if (widget.branchPuller != null) {
        pullRes = await widget.branchPuller!(_localPath, targetBranch);
      } else {
        if (_authType == GitAuthType.token && _token.trim().isEmpty) {
          throw Exception(
            'El modo de autenticación actual es Token PAT, pero no hay ningún token configurado.',
          );
        }

        final git = GitService(
          workingDirectory: _localPath,
          cancelToken: cancelToken,
          onCommandLog: (log) {
            if (mounted) {
              setState(() => _commandLogs.add(log));
            }
          },
        );

        final activeBranch = await git.getCurrentBranch();
        if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
        if (activeBranch != targetBranch) {
          final existsLocally = await git.branchExists(targetBranch);
          final checkoutRes = existsLocally
              ? await git.checkout(
                  targetBranch,
                  description:
                      'Posicionando en rama $targetBranch antes de hacer pull',
                )
              : await git.checkoutRemoteBranch(
                  targetBranch,
                  description:
                      'Creando seguimiento local para origin/$targetBranch antes de hacer pull',
                );
          if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
          if (!checkoutRes.isSuccess) {
            throw Exception(
              'Error al cambiar a rama $targetBranch: ${checkoutRes.output}',
            );
          }
        }

        pullRes = await git.pull(
          branch: targetBranch,
          remoteUrl: _remoteUrl,
          authType: _authType,
          username: _username,
          token: _token,
          description:
              'Actualizando rama $targetBranch desde origin (git pull origin $targetBranch)',
        );
      }

      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;

      if (!pullRes.isSuccess) {
        final detail = pullRes.output.isNotEmpty
            ? pullRes.output
            : pullRes.stderr;
        final isAuth = GitService.isAuthenticationError(detail);
        setState(() {
          _pullingBranch = false;
          _stepStatus = '';
          _isAuthError = isAuth;
          _errorMessage =
              'Error al actualizar rama $targetBranch: ${GitService.cleanRemoteErrorMessage(detail)}';
        });
        AppToast.error('Error al hacer pull de $targetBranch');
        return;
      }

      final catalog = await _fetchBranchCatalog(
        localPath: _localPath,
        remoteUrl: _remoteUrl,
        authType: _authType,
        username: _username,
        token: _token,
        fetchRemote: false,
      );

      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
      setState(() {
        _pullingBranch = false;
        _stepStatus = '';
        _checkedOutBranch = catalog.checkedOutBranch ?? targetBranch;
        if (catalog.branches.isNotEmpty) {
          _availableBranches = catalog.branches;
        }
      });
      AppToast.success('Rama $targetBranch actualizada correctamente');
    } catch (e) {
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
      final raw = e.toString().replaceFirst('Exception: ', '');
      final isAuth = GitService.isAuthenticationError(raw);
      setState(() {
        _pullingBranch = false;
        _stepStatus = '';
        _isAuthError = isAuth;
        _errorMessage = raw;
      });
      AppToast.error('Error al hacer pull: $raw');
    } finally {
      _releaseGitCancelToken(cancelToken);
      if (mounted && _pullingBranch) {
        setState(() {
          _pullingBranch = false;
          _stepStatus = '';
        });
      }
    }
  }

  Future<void> _openGlobalGitConfig() async {
    await GitRepositoryConfigDialog.show(
      context,
      onConfigChanged: () {
        _initContext();
      },
    );
  }

  Future<void> _pickTicketOverrideRepo() async {
    final ticketId = widget.ticket.id.trim();
    final selected = await FilePicker.getDirectoryPath(
      dialogTitle:
          'Seleccionar clon Git local para este ticket (con carpeta .git)',
      initialDirectory: _localPath.isNotEmpty ? _localPath : null,
    );
    if (selected == null || selected.trim().isEmpty) return;
    final trimmed = selected.trim();
    if (!GitService.hasDotGitSync(trimmed)) {
      AppToast.warning(
        'La carpeta seleccionada no contiene un repositorio Git (.git)',
      );
    }
    if (ticketId.isNotEmpty) {
      await GitRepositoryConfigService().saveTicketLocalRepoOverride(
        ticketId,
        trimmed,
      );
    } else {
      final cfg = await GitRepositoryConfigService().getConfig();
      await GitRepositoryConfigService().saveConfig(
        rutaRepositorio: cfg.rutaRepositorio,
        rutaDirectorioLocal: trimmed,
        authType: cfg.authType,
        gitUsername: cfg.gitUsername,
        personalAccessToken: cfg.personalAccessToken,
      );
    }
    await _initContext();
  }

  Future<void> _clearTicketOverrideRepo() async {
    final ticketId = widget.ticket.id.trim();
    if (ticketId.isEmpty) return;
    await GitRepositoryConfigService().clearTicketLocalRepoOverride(ticketId);
    await _initContext();
  }

  Future<void> _openAuthRecoveryAndRetry({
    String? errorDetail,
    bool retryAfterAuth = true,
  }) async {
    final authenticated = await GitAuthRecoveryDialog.show(
      context,
      remoteUrl: _remoteUrl,
      errorDetail: errorDetail,
    );
    if (!mounted) return;
    if (authenticated) {
      await _initContext();
      if (!mounted) return;
      if (retryAfterAuth) {
        await _executeGenerateAndPush(allowAutoAuthPrompt: false);
      }
    }
  }

  Future<void> _openRemoteRepository() async {
    final webUrl = GitService.buildWebRepositoryUrl(
      remoteUrl: _remoteUrl,
      branchName: _currentBranch,
    );
    if (webUrl.isEmpty) {
      AppToast.warning('El enlace remoto al repositorio no está configurado');
      return;
    }
    final uri = Uri.tryParse(webUrl);
    if (uri == null || !uri.hasScheme) {
      AppToast.error('La URL del repositorio no es válida: $webUrl');
      return;
    }
    try {
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        AppToast.error('No se pudo abrir el repositorio en el navegador');
      }
    } catch (e) {
      AppToast.error('Error al abrir el repositorio: $e');
    }
  }

  String? _selectedCategoryFilter;

  void _selectAllArtifacts() {
    if (_executing) return;
    setState(() {
      _selectedArtifactKeys
        ..clear()
        ..addAll(_allArtifacts.map((a) => a.selectionKey));
    });
  }

  void _deselectAllArtifacts() {
    if (_executing) return;
    setState(() {
      _selectedArtifactKeys.clear();
    });
  }

  void _toggleArtifactSelection(_ArtifactItem item, bool? selected) {
    if (_executing) return;
    setState(() {
      if (selected ?? !_selectedArtifactKeys.contains(item.selectionKey)) {
        _selectedArtifactKeys.add(item.selectionKey);
      } else {
        _selectedArtifactKeys.remove(item.selectionKey);
      }
    });
  }

  List<DeployTicketOrderItem> _buildCurrentOrderItems() {
    var nextActiveOrder = 1;
    return [
      for (final art in _allArtifacts)
        DeployTicketOrderItem(
          categoria: art.categoria,
          nombre: art.nombre,
          nuOrden: _selectedArtifactKeys.contains(art.selectionKey)
              ? nextActiveOrder++
              : 0,
          splitPart: art.splitPart,
          excluido: !_selectedArtifactKeys.contains(art.selectionKey),
        ),
    ];
  }

  Map<String, int> _computeDynamicOrderByKey() {
    final map = <String, int>{};
    var nextActiveOrder = 1;
    for (final art in _allArtifacts) {
      if (_selectedArtifactKeys.contains(art.selectionKey)) {
        map[art.selectionKey] = nextActiveOrder++;
      }
    }
    return map;
  }

  DeployTicket _buildFilteredTicket() {
    List<String> filterStrings(List<String> source, String category) {
      final result = <String>[];
      var idx = 0;
      for (final raw in source) {
        final name = raw.trim();
        if (name.isEmpty) continue;
        final key = '$category::$idx::$name';
        if (_selectedArtifactKeys.contains(key)) {
          result.add(raw);
        }
        idx++;
      }
      return result;
    }

    List<DeployTicketScript> filterScripts(
      List<DeployTicketScript> source,
      String category,
    ) {
      final result = <DeployTicketScript>[];
      var idx = 0;
      for (final script in source) {
        final name = script.nombre.trim();
        if (name.isEmpty) continue;
        final key = '$category::$idx::$name';
        if (_selectedArtifactKeys.contains(key)) {
          result.add(script);
        }
        idx++;
      }
      return result;
    }

    // Para RSQL, conservar el script .yaml padre si al menos una de sus partes
    // (o el archivo completo si no está dividido) está seleccionada.
    final selectedRsqlIndices = <int>{};
    for (final art in _allArtifacts) {
      if (art.categoria == 'RSQL' &&
          _selectedArtifactKeys.contains(art.selectionKey)) {
        selectedRsqlIndices.add(art.categoryIndex);
      }
    }
    final filteredRsql = <DeployTicketScript>[];
    var rsqlIdx = 0;
    for (final script in widget.ticket.reverseSql) {
      if (script.nombre.trim().isEmpty) continue;
      if (selectedRsqlIndices.contains(rsqlIdx)) {
        filteredRsql.add(script);
      }
      rsqlIdx++;
    }

    return widget.ticket.copyWith(
      reglasNegocio: filterStrings(widget.ticket.reglasNegocio, 'RN'),
      procedimientos: filterStrings(widget.ticket.procedimientos, 'PROC'),
      paquetes: filterStrings(widget.ticket.paquetes, 'PCK'),
      funciones: filterStrings(widget.ticket.funciones, 'FUN'),
      sql: filterScripts(widget.ticket.sql, 'SQL'),
      reverseSql: filteredRsql,
      objetos: filterStrings(widget.ticket.objetos, 'OBJ'),
      triggers: filterStrings(widget.ticket.triggers, 'TRG'),
      bloqueLogico: filterScripts(widget.ticket.bloqueLogico, 'BLK'),
      ordenEjecucion: _buildCurrentOrderItems(),
    );
  }

  Future<void> _executeGenerateAndPush({
    bool allowAutoAuthPrompt = true,
  }) async {
    if (_selectedArtifactKeys.isEmpty) {
      AppToast.warning('Selecciona al menos un archivo para hacer push');
      return;
    }

    final targetBranch = _currentBranch.trim();
    if (targetBranch.isEmpty) {
      AppToast.warning('Selecciona una rama destino para hacer push');
      return;
    }
    if (GitService.isProtectedBranch(targetBranch)) {
      AppToast.error(
        'No se permite hacer push directo a la rama protegida "$targetBranch". Selecciona otra rama.',
      );
      return;
    }

    final branchCheck = _branchTicketCheck;
    if (branchCheck.belongsToOtherTicket) {
      final action = await _confirmPushOnOtherTicketBranch(branchCheck);
      if (!mounted) return;
      if (action == _WrongBranchAction.createNewBranch) {
        await _openCreateHotfixBranchFlow();
        return;
      }
      if (action != _WrongBranchAction.pushSelected) {
        return;
      }
    }

    final commitMsg = _commitMsgCtrl.text.trim();
    if (commitMsg.isEmpty) {
      AppToast.error('El mensaje de commit es obligatorio');
      return;
    }

    if (_localPath.isEmpty || !Directory(_localPath).existsSync()) {
      AppToast.error(
        'La ruta del repositorio Git local no está configurada o no existe en disco',
      );
      return;
    }

    if (!GitService.hasDotGitSync(_localPath)) {
      AppToast.error(
        'La carpeta configurada no contiene un repositorio Git (.git)',
      );
      setState(() {
        _isAuthError = false;
        _errorMessage =
            'La ruta local configurada no contiene un repositorio Git (.git):\n$_localPath\n\nConfigura la ruta del clon Git antes de continuar.';
      });
      return;
    }

    if (_remoteUrl.isEmpty) {
      AppToast.error('El enlace remoto al repositorio no está configurado');
      return;
    }

    try {
      final testFile = File(
        '$_localPath${Platform.pathSeparator}.git_push_test_${DateTime.now().millisecondsSinceEpoch}',
      );
      testFile.writeAsStringSync('test');
      testFile.deleteSync();
    } catch (e) {
      AppToast.error(
        'Sin permisos de escritura en la carpeta local del repositorio',
      );
      setState(() {
        _isAuthError = false;
        _errorMessage =
            'No hay permisos de escritura en la carpeta seleccionada:\n$_localPath\n\nDetalle: $e';
      });
      return;
    }

    final cancelToken = _startGitCancelToken();
    setState(() {
      _executing = true;
      _completed = false;
      _successMessage = null;
      _errorMessage = null;
      _isAuthError = false;
      _stepStatus = 'Verificando rama destino $targetBranch...';
      _commandLogs.clear();
    });

    String? detectedAuthFailureDetail;

    try {
      if (_authType == GitAuthType.token && _token.trim().isEmpty) {
        detectedAuthFailureDetail =
            'El modo de autenticación actual es Token PAT, pero no hay ningún token configurado.';
        throw Exception(detectedAuthFailureDetail);
      }

      // 1. Comprobar que estemos en la rama destino antes de generar archivos
      //    (evita colisiones de archivos sin trackear al cambiar de rama)
      final git = GitService(
        workingDirectory: _localPath,
        cancelToken: cancelToken,
        onCommandLog: (log) {
          if (mounted) {
            setState(() {
              _commandLogs.add(log);
            });
          }
        },
      );
      final activeBranch = await git.getCurrentBranch();
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;

      if (activeBranch != targetBranch) {
        setState(() => _stepStatus = 'Cambiando a rama $targetBranch...');
        final branchExistsLocally = await git.branchExists(targetBranch);
        if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
        if (branchExistsLocally) {
          final checkoutRes = await git.checkout(
            targetBranch,
            description: 'Posicionando en rama de trabajo $targetBranch',
          );
          if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
          if (!checkoutRes.isSuccess) {
            throw Exception(
              'Error al cambiar a rama $targetBranch: ${checkoutRes.stderr}',
            );
          }
        } else {
          final isRemoteOnly = _availableBranches.any(
            (b) => b.name == targetBranch && b.isRemote && !b.isLocal,
          );
          final checkoutRes = isRemoteOnly
              ? await git.checkoutRemoteBranch(
                  targetBranch,
                  description:
                      'Creando seguimiento local para rama remota origin/$targetBranch',
                )
              : await git.createAndCheckoutBranch(
                  targetBranch,
                  description: 'Creando y posicionando en rama $targetBranch',
                );
          if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
          if (!checkoutRes.isSuccess) {
            throw Exception(
              'Error al preparar rama $targetBranch: ${checkoutRes.output}',
            );
          }
        }
      }

      // 1b. Verificar si la rama base (master/main) tiene cambios remotos nuevos;
      //     de ser así, actualizar el hotfix integrando origin/<baseBranch> antes de exportar y hacer push.
      final baseBranch = await git.resolveDefaultBaseBranch();
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;

      setState(
        () => _stepStatus =
            'Verificando si origin/$baseBranch tiene cambios nuevos...',
      );
      final fetchBaseRes = await git.fetch(
        branch: baseBranch,
        remoteUrl: _remoteUrl,
        authType: _authType,
        username: _username,
        token: _token,
        description:
            'Consultando cambios recientes en origin/$baseBranch antes del push',
      );
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;

      if (!fetchBaseRes.isSuccess) {
        final fetchDetail = fetchBaseRes.output.isNotEmpty
            ? fetchBaseRes.output
            : fetchBaseRes.stderr;
        if (GitService.isAuthenticationError(fetchDetail)) {
          detectedAuthFailureDetail = fetchDetail;
        }
        throw Exception(
          'Error al consultar cambios en origin/$baseBranch: ${GitService.cleanRemoteErrorMessage(fetchDetail)}',
        );
      }

      final pendingFromBase = await git.countCommitsBetween(
        'HEAD',
        'origin/$baseBranch',
        description:
            'Verificando commits en origin/$baseBranch pendientes de integrar en $targetBranch',
      );
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;

      if (pendingFromBase != null && pendingFromBase > 0) {
        setState(
          () => _stepStatus =
              'Actualizando $targetBranch con $pendingFromBase cambio(s) de origin/$baseBranch...',
        );
        final mergeRes = await git.merge(
          'origin/$baseBranch',
          noEdit: true,
          description:
              'Integrando $pendingFromBase commit(s) nuevo(s) de origin/$baseBranch en $targetBranch',
        );
        if (!mounted || _cancelRequested || cancelToken.isCancelled) return;

        if (!mergeRes.isSuccess) {
          await git.abortMerge(
            description:
                'Revirtiendo merge con conflictos desde origin/$baseBranch',
          );
          final mergeDetail = mergeRes.output.isNotEmpty
              ? mergeRes.output
              : mergeRes.stderr;
          throw Exception(
            'La rama $baseBranch tiene $pendingFromBase cambio(s) nuevo(s) que generan conflictos al integrarse con $targetBranch. '
            'Se abortó el merge para mantener el repositorio limpio; resuelve el conflicto manualmente antes de hacer push.\n\nDetalle: $mergeDetail',
          );
        }
      }

      // 2. Generar scripts directamente en el clon Git local (sin .xlsx ni paseambientescript)
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
      setState(
        () => _stepStatus = 'Extrayendo y generando scripts SQL de hotfix...',
      );
      final exporter = DeployTicketExporterService.instance;
      final filteredTicket = _buildFilteredTicket();
      final exported = await exporter.exportarScriptsHotfix(
        ticket: filteredTicket,
        targetDirectoryPath: _localPath,
        onProgress: (p) {
          if (mounted && !_cancelRequested) {
            setState(() {
              _stepStatus = p.mensaje;
            });
          }
        },
      );
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;

      if (exported.isEmpty) {
        throw Exception(
          'No se encontraron scripts SQL para exportar en este ticket. Operación cancelada.',
        );
      }

      setState(() {
        _exportedFiles = exported;
      });

      // 3. Stage de los archivos generados (excluyendo cualquier .xlsx)
      setState(() => _stepStatus = 'Añadiendo archivos al commit (git add)...');
      final relativeFiles = <String>[];
      for (final f in exported) {
        if (f.nombreArchivo.toLowerCase().endsWith('.xlsx')) continue;
        final file = File(f.rutaCompleta);
        if (file.path.startsWith(_localPath)) {
          final rel = file.path
              .substring(_localPath.length)
              .replaceAll(RegExp(r'^[\\/]+'), '');
          relativeFiles.add(rel);
        } else {
          relativeFiles.add(f.rutaCompleta);
        }
      }

      if (relativeFiles.isNotEmpty) {
        final addRes = await git.addFiles(
          relativeFiles,
          description:
              'Añadiendo ${relativeFiles.length} script(s) SQL al área de preparación (staging)',
        );
        if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
        if (!addRes.isSuccess) {
          final addAllRes = await git.add(
            '.',
            description: 'Añadiendo todos los cambios detectados (git add .)',
          );
          if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
          if (!addAllRes.isSuccess) {
            throw Exception(
              'Error al añadir archivos a Git (git add): ${addAllRes.stderr}',
            );
          }
        }
      } else {
        final addAllRes = await git.add(
          '.',
          description: 'Añadiendo todos los cambios detectados (git add .)',
        );
        if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
        if (!addAllRes.isSuccess) {
          throw Exception(
            'Error al añadir archivos a Git (git add): ${addAllRes.stderr}',
          );
        }
      }

      // 4. Commit
      setState(() => _stepStatus = 'Realizando commit en $_currentBranch...');
      final commitRes = await git.commit(
        commitMsg,
        description: 'Confirmando cambios con mensaje: "$commitMsg"',
      );
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
      if (!commitRes.isSuccess &&
          !commitRes.stdout.contains('nothing to commit')) {
        throw Exception('Error en commit: ${commitRes.output}');
      }

      // 5. Push al servidor remoto con autorización (Token PAT / Sistema GCM / SSH)
      setState(
        () => _stepStatus =
            'Haciendo push de $_currentBranch al servidor remoto...',
      );
      final pushRes = await git.push(
        branchName: _currentBranch,
        remoteUrl: _remoteUrl,
        authType: _authType,
        username: _username,
        token: _token,
        description:
            'Subiendo rama $_currentBranch al servidor remoto (git push origin $_currentBranch)',
      );
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
      if (!pushRes.isSuccess) {
        final pushDetail = pushRes.output.isNotEmpty
            ? pushRes.output
            : pushRes.stderr;
        if (GitService.isAuthenticationError(pushDetail)) {
          detectedAuthFailureDetail = pushDetail;
        }
        throw Exception('Error en push remoto: $pushDetail');
      }

      // 5b. Generar archivos locales de publicación (.xlsx y auditoría) en la carpeta de archivos del ticket (si existe) o en <_localPath>/publish
      setState(
        () => _stepStatus =
            'Generando archivos de publicación en carpeta publish/...',
      );
      final ticketExportRoot =
          await DeployTicketExporterService.getExportRootDir(
            ticket: widget.ticket,
            includeGlobalFallback: false,
          );
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
      final basePublishRoot =
          (ticketExportRoot != null &&
              ticketExportRoot.trim().isNotEmpty &&
              Directory(ticketExportRoot.trim()).existsSync())
          ? ticketExportRoot.trim()
          : _localPath;
      final publishDirPath = '$basePublishRoot${Platform.pathSeparator}publish';
      await exporter.generarPublishHotfix(
        ticket: filteredTicket,
        exportedScripts: exported,
        publishDirectoryPath: publishDirPath,
      );
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;

      // 6. Actualizar ticket en el servidor con el enlace remoto (sin pisar rutaDirectorioLocal de archivos)
      setState(
        () => _stepStatus = 'Guardando enlace de hotfix en el servidor...',
      );
      final activeUser =
          (procedimientosProvider.cdUsuario.trim().isNotEmpty
                  ? procedimientosProvider.cdUsuario.trim()
                  : DeployTicketService.currentUser)
              .toUpperCase();

      final updatedTicket = widget.ticket.copyWith(
        rutaRepositorio: _remoteUrl,
        usuarioActualiza: activeUser,
        ordenEjecucion: _saveExclusionsToTicket
            ? _buildCurrentOrderItems()
            : widget.ticket.ordenEjecucion,
      );

      final persistedTicket = await DeployTicketService.instance.save(
        updatedTicket,
      );

      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
      final successText =
          'Push realizado con éxito en rama $_currentBranch (${exported.length} scripts)';
      AppToast.success(successText);
      setState(() {
        _executing = false;
        _completed = true;
        _completedTicket = persistedTicket;
        _publishDirPath = publishDirPath;
        _stepStatus = '';
        _successMessage = '¡$successText!';
      });
    } catch (e) {
      AppLog.instance.error('Error en Push Hotfix: $e', source: 'PushHotfix');
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
      final cleanError = e.toString().replaceFirst('Exception: ', '');
      final isAuth =
          detectedAuthFailureDetail != null ||
          GitService.isAuthenticationError(cleanError);
      setState(() {
        _executing = false;
        _stepStatus = '';
        _errorMessage = cleanError;
        _isAuthError = isAuth;
      });

      if (isAuth && allowAutoAuthPrompt) {
        await _openAuthRecoveryAndRetry(
          errorDetail: detectedAuthFailureDetail ?? cleanError,
          retryAfterAuth: true,
        );
      }
    } finally {
      _releaseGitCancelToken(cancelToken);
      if (mounted && _executing) {
        setState(() {
          _executing = false;
          _stepStatus = '';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final bg = isDark ? const Color(0xFF1E1F25) : Colors.white;
    final headerBg = isDark ? const Color(0xFF26262B) : const Color(0xFFF6F8FA);
    final borderColor = isDark ? const Color(0xFF33353F) : Colors.grey.shade300;
    final cardBg = isDark ? const Color(0xFF252731) : const Color(0xFFF8FAFC);
    final inputBg = isDark ? const Color(0xFF1B1C22) : Colors.white;

    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 610,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isDark
                  ? borderColor
                  : cs.outlineVariant.withValues(alpha: 0.7),
              width: 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.12),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Encabezado ConstellationHeader con gradiente verde esmeralda
              ConstellationHeader(
                height: 64,
                onDark: true,
                lineColor: Colors.white.withValues(alpha: 0.25),
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                ),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      const Color(0xFF059669), // Emerald-600
                      Color.lerp(
                            const Color(0xFF047857), // Emerald-700
                            isDark ? Colors.black : const Color(0xFF064E3B),
                            0.4,
                          ) ??
                          const Color(0xFF047857),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(16),
                    topRight: Radius.circular(16),
                  ),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.35),
                          width: 1.6,
                        ),
                      ),
                      child: const Icon(
                        Icons.cloud_upload_rounded,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Text(
                            'Generar Scripts y Realizar Push',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14.5,
                              color: Colors.white,
                              letterSpacing: 0.2,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Rama: ${_currentBranch.isEmpty ? "(sin seleccionar)" : _currentBranch} | Ticket #${widget.ticket.numeroSolicitud}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Color(0xFFA7F3D0), // Emerald-200
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('push_open_publish_header_btn'),
                      icon: const Icon(Icons.folder_open_rounded, size: 19),
                      color: Colors.white70,
                      hoverColor: Colors.white24,
                      tooltip: 'Abrir carpeta publish/ en el explorador',
                      onPressed: _openPublishFolder,
                    ),
                    IconButton(
                      icon: const Icon(Icons.public_rounded, size: 19),
                      color: Colors.white70,
                      hoverColor: Colors.white24,
                      tooltip: 'Abrir repositorio remoto en el navegador',
                      onPressed: _openRemoteRepository,
                    ),
                    IconButton(
                      icon: const Icon(Icons.lock_person_rounded, size: 19),
                      color: Colors.white70,
                      hoverColor: Colors.white24,
                      tooltip: 'Autenticar Git (PAT / Sistema GCM / SSH)',
                      onPressed: _isBusy
                          ? null
                          : () => _openAuthRecoveryAndRetry(
                              retryAfterAuth: false,
                            ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.settings_rounded, size: 19),
                      color: Colors.white70,
                      hoverColor: Colors.white24,
                      tooltip: 'Configurar Repositorio Git Global',
                      onPressed: _isBusy ? null : _openGlobalGitConfig,
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
                      color: Colors.white70,
                      hoverColor: Colors.white24,
                      tooltip: _isBusy
                          ? 'Cancelar operación y cerrar'
                          : 'Cerrar',
                      onPressed: _handleCancelOrClose,
                    ),
                  ],
                ),
              ),

              // Contenido
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: _loading
                      ? SizedBox(
                          height: 160,
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'Preparando cambios para push...',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Resumen de artefactos a generar
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: cardBg,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: borderColor),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.auto_awesome_motion_rounded,
                                        size: 16,
                                        color: cs.primary,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          'Artefactos a generar y subir al servidor:',
                                          style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 12,
                                            color: isDark
                                                ? Colors.white
                                                : Colors.black87,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        '(excluyendo .xlsx)',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: isDark
                                              ? Colors.white54
                                              : Colors.black45,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      if (widget
                                          .ticket
                                          .reglasNegocio
                                          .isNotEmpty)
                                        _badge(
                                          'RN: ${widget.ticket.reglasNegocio.length}',
                                          Colors.blue,
                                        ),
                                      if (widget
                                          .ticket
                                          .procedimientos
                                          .isNotEmpty)
                                        _badge(
                                          'PROC: ${widget.ticket.procedimientos.length}',
                                          Colors.deepOrange,
                                        ),
                                      if (widget.ticket.paquetes.isNotEmpty)
                                        _badge(
                                          'PCK: ${widget.ticket.paquetes.length}',
                                          Colors.purple,
                                        ),
                                      if (widget.ticket.funciones.isNotEmpty)
                                        _badge(
                                          'FUN: ${widget.ticket.funciones.length}',
                                          Colors.teal,
                                        ),
                                      if (widget.ticket.sql.isNotEmpty)
                                        _badge(
                                          'SQL: ${widget.ticket.sql.length}',
                                          Colors.amber,
                                        ),
                                      if (widget.ticket.reverseSql.isNotEmpty)
                                        _badge(
                                          'RSQL: ${widget.ticket.reverseSql.length}',
                                          Colors.deepOrange,
                                        ),
                                      if (widget.ticket.objetos.isNotEmpty)
                                        _badge(
                                          'OBJ: ${widget.ticket.objetos.length}',
                                          Colors.indigo,
                                        ),
                                      if (widget.ticket.triggers.isNotEmpty)
                                        _badge(
                                          'TRG: ${widget.ticket.triggers.length}',
                                          Colors.cyan,
                                        ),
                                      if (widget.ticket.bloqueLogico.isNotEmpty)
                                        _badge(
                                          'BLK: ${widget.ticket.bloqueLogico.length}',
                                          Colors.pink,
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Divider(height: 1, color: borderColor),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.folder_outlined,
                                        size: 14,
                                        color: isDark
                                            ? Colors.white54
                                            : Colors.black54,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          'Clon Git local${_isTicketOverride ? " (ticket)" : " (global)"}: ${_localPath.isEmpty ? "(No configurado)" : _localPath}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontFamily: 'Consolas, monospace',
                                            color: _localPath.isEmpty
                                                ? Colors.amber.shade700
                                                : (isDark
                                                      ? Colors.white70
                                                      : Colors.black87),
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      TextButton.icon(
                                        onPressed: _executing
                                            ? null
                                            : _pickTicketOverrideRepo,
                                        icon: const Icon(
                                          Icons.drive_folder_upload_rounded,
                                          size: 13,
                                        ),
                                        label: const Text(
                                          'Cambiar ruta',
                                          style: TextStyle(fontSize: 10.5),
                                        ),
                                        style: TextButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          minimumSize: Size.zero,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
                                      ),
                                      if (_isTicketOverride) ...[
                                        const SizedBox(width: 4),
                                        TextButton(
                                          onPressed: _executing
                                              ? null
                                              : _clearTicketOverrideRepo,
                                          style: TextButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            minimumSize: Size.zero,
                                            tapTargetSize: MaterialTapTargetSize
                                                .shrinkWrap,
                                          ),
                                          child: const Text(
                                            'Usar global',
                                            style: TextStyle(fontSize: 10.5),
                                          ),
                                        ),
                                      ],
                                      const SizedBox(width: 4),
                                      TextButton.icon(
                                        onPressed: _executing
                                            ? null
                                            : _openGlobalGitConfig,
                                        icon: const Icon(
                                          Icons.settings_outlined,
                                          size: 13,
                                        ),
                                        label: const Text(
                                          'Config. Git',
                                          style: TextStyle(fontSize: 10.5),
                                        ),
                                        style: TextButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          minimumSize: Size.zero,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.cloud_outlined,
                                        size: 14,
                                        color: isDark
                                            ? Colors.white54
                                            : Colors.black54,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          'Servidor remoto: $_remoteUrl',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontFamily: 'Consolas, monospace',
                                            color: isDark
                                                ? Colors.white70
                                                : Colors.black87,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.shield_outlined,
                                        size: 14,
                                        color: isDark
                                            ? Colors.white54
                                            : Colors.black54,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          'Autorización: ${_authType == GitAuthType.token ? "HTTPS (Token PAT)" : (_authType == GitAuthType.system ? "Sistema / GCM (Navegador)" : "SSH (Clave local)")}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: isDark
                                                ? Colors.white70
                                                : Colors.black87,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        onPressed: _openRemoteRepository,
                                        icon: const Icon(
                                          Icons.public_rounded,
                                          size: 14,
                                        ),
                                        tooltip:
                                            'Ir al repositorio remoto en el navegador',
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.all(4),
                                        constraints: const BoxConstraints(),
                                      ),
                                      const SizedBox(width: 4),
                                      TextButton.icon(
                                        onPressed: _isBusy
                                            ? null
                                            : () => _openAuthRecoveryAndRetry(
                                                retryAfterAuth: false,
                                              ),
                                        icon: const Icon(
                                          Icons.lock_person_rounded,
                                          size: 13,
                                        ),
                                        label: const Text(
                                          'Autenticar',
                                          style: TextStyle(fontSize: 10.5),
                                        ),
                                        style: TextButton.styleFrom(
                                          visualDensity: VisualDensity.compact,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 2,
                                          ),
                                          minimumSize: Size.zero,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Divider(height: 1, color: borderColor),
                                  const SizedBox(height: 10),
                                  _buildBranchSelectorSection(
                                    isDark: isDark,
                                    borderColor: borderColor,
                                    cs: cs,
                                  ),
                                ],
                              ),
                            ),

                            const SizedBox(height: 16),
                            // Selección de archivos a subir y acceso a abrir en editor SQL
                            Builder(
                              builder: (context) {
                                final allArtifacts = _allArtifacts;
                                final categories = allArtifacts
                                    .map((a) => a.categoria)
                                    .toSet()
                                    .toList();

                                final filteredArtifacts =
                                    _selectedCategoryFilter == null
                                    ? allArtifacts
                                    : allArtifacts
                                          .where(
                                            (a) =>
                                                a.categoria ==
                                                _selectedCategoryFilter,
                                          )
                                          .toList();

                                final allSelected =
                                    allArtifacts.isNotEmpty &&
                                    _selectedArtifactKeys.length ==
                                        allArtifacts.length;
                                final noneSelected =
                                    _selectedArtifactKeys.isEmpty;

                                return Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: cardBg,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: borderColor),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Icon(
                                            Icons.description_outlined,
                                            size: 16,
                                            color: Colors.teal.shade400,
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              'Archivos / Scripts a subir (${_selectedArtifactKeys.length}/${allArtifacts.length}):',
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                                color: isDark
                                                    ? Colors.white
                                                    : Colors.black87,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          if (allArtifacts.isNotEmpty) ...[
                                            TextButton.icon(
                                              onPressed:
                                                  (_executing || allSelected)
                                                  ? null
                                                  : _selectAllArtifacts,
                                              icon: const Icon(
                                                Icons.done_all_rounded,
                                                size: 14,
                                              ),
                                              label: const Text(
                                                'Seleccionar todos',
                                                style: TextStyle(fontSize: 11),
                                              ),
                                              style: TextButton.styleFrom(
                                                visualDensity:
                                                    VisualDensity.compact,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 4,
                                                    ),
                                                minimumSize: Size.zero,
                                                tapTargetSize:
                                                    MaterialTapTargetSize
                                                        .shrinkWrap,
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            TextButton.icon(
                                              onPressed:
                                                  (_executing || noneSelected)
                                                  ? null
                                                  : _deselectAllArtifacts,
                                              icon: const Icon(
                                                Icons.remove_done_rounded,
                                                size: 14,
                                              ),
                                              label: const Text(
                                                'Deseleccionar todos',
                                                style: TextStyle(fontSize: 11),
                                              ),
                                              style: TextButton.styleFrom(
                                                visualDensity:
                                                    VisualDensity.compact,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 4,
                                                    ),
                                                minimumSize: Size.zero,
                                                tapTargetSize:
                                                    MaterialTapTargetSize
                                                        .shrinkWrap,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                      if (categories.length > 1) ...[
                                        const SizedBox(height: 8),
                                        SingleChildScrollView(
                                          scrollDirection: Axis.horizontal,
                                          child: Row(
                                            children: [
                                              ChoiceChip(
                                                label: Text(
                                                  'Todos (${allArtifacts.length})',
                                                  style: const TextStyle(
                                                    fontSize: 10.5,
                                                  ),
                                                ),
                                                selected:
                                                    _selectedCategoryFilter ==
                                                    null,
                                                onSelected: (_) {
                                                  setState(() {
                                                    _selectedCategoryFilter =
                                                        null;
                                                  });
                                                },
                                                visualDensity:
                                                    VisualDensity.compact,
                                                materialTapTargetSize:
                                                    MaterialTapTargetSize
                                                        .shrinkWrap,
                                              ),
                                              for (final cat in categories) ...[
                                                const SizedBox(width: 6),
                                                ChoiceChip(
                                                  label: Text(
                                                    '$cat (${allArtifacts.where((a) => a.categoria == cat).length})',
                                                    style: const TextStyle(
                                                      fontSize: 10.5,
                                                    ),
                                                  ),
                                                  selected:
                                                      _selectedCategoryFilter ==
                                                      cat,
                                                  onSelected: (_) {
                                                    setState(() {
                                                      _selectedCategoryFilter =
                                                          cat;
                                                    });
                                                  },
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                  materialTapTargetSize:
                                                      MaterialTapTargetSize
                                                          .shrinkWrap,
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 8),
                                      if (allArtifacts.isEmpty)
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 8,
                                          ),
                                          child: Text(
                                            'No se han registrado artefactos en este ticket.',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontStyle: FontStyle.italic,
                                              color: isDark
                                                  ? Colors.white54
                                                  : Colors.black54,
                                            ),
                                          ),
                                        )
                                      else if (filteredArtifacts.isEmpty)
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 8,
                                          ),
                                          child: Text(
                                            'Sin coincidencias para el filtro aplicado.',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontStyle: FontStyle.italic,
                                              color: isDark
                                                  ? Colors.white54
                                                  : Colors.black54,
                                            ),
                                          ),
                                        )
                                      else
                                        Builder(
                                          builder: (context) {
                                            final dynamicOrderMap =
                                                _computeDynamicOrderByKey();
                                            return Container(
                                              constraints: const BoxConstraints(
                                                maxHeight: 200,
                                              ),
                                              child: ListView.separated(
                                                shrinkWrap: true,
                                                itemCount:
                                                    filteredArtifacts.length,
                                                separatorBuilder: (_, _) =>
                                                    Divider(
                                                      height: 1,
                                                      color: borderColor
                                                          .withValues(
                                                            alpha: 0.5,
                                                          ),
                                                    ),
                                                itemBuilder: (context, idx) {
                                                  final art =
                                                      filteredArtifacts[idx];
                                                  final isSelected =
                                                      _selectedArtifactKeys
                                                          .contains(
                                                            art.selectionKey,
                                                          );
                                                  final effectiveOrder =
                                                      dynamicOrderMap[art
                                                          .selectionKey];
                                                  final isSplitPart =
                                                      art.categoria == 'RSQL' &&
                                                      art.splitPart != null;
                                                  final tablesSummary = art
                                                      .groupTables
                                                      .map(
                                                        (t) => t.toUpperCase(),
                                                      )
                                                      .join(', ');
                                                  return InkWell(
                                                    onTap: _executing
                                                        ? null
                                                        : () =>
                                                              _toggleArtifactSelection(
                                                                art,
                                                                !isSelected,
                                                              ),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          6,
                                                        ),
                                                    child: Padding(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 4,
                                                            vertical: 4,
                                                          ),
                                                      child: Row(
                                                        children: [
                                                          SizedBox(
                                                            width: 28,
                                                            height: 28,
                                                            child: Checkbox(
                                                              key: ValueKey(
                                                                'push_artifact_checkbox_${art.orderIdentityKey}',
                                                              ),
                                                              value: isSelected,
                                                              visualDensity:
                                                                  VisualDensity
                                                                      .compact,
                                                              materialTapTargetSize:
                                                                  MaterialTapTargetSize
                                                                      .shrinkWrap,
                                                              onChanged:
                                                                  _executing
                                                                  ? null
                                                                  : (val) =>
                                                                        _toggleArtifactSelection(
                                                                          art,
                                                                          val,
                                                                        ),
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            width: 4,
                                                          ),
                                                          Container(
                                                            constraints:
                                                                BoxConstraints(
                                                                  minWidth:
                                                                      isSelected
                                                                      ? 28
                                                                      : 54,
                                                                ),
                                                            alignment: Alignment
                                                                .center,
                                                            padding:
                                                                const EdgeInsets.symmetric(
                                                                  horizontal: 5,
                                                                  vertical: 1.5,
                                                                ),
                                                            decoration: BoxDecoration(
                                                              color: isSelected
                                                                  ? (isDark
                                                                        ? Colors
                                                                              .white10
                                                                        : Colors
                                                                              .grey
                                                                              .shade200)
                                                                  : Colors.orange.withValues(
                                                                      alpha:
                                                                          isDark
                                                                          ? 0.2
                                                                          : 0.14,
                                                                    ),
                                                              borderRadius:
                                                                  BorderRadius.circular(
                                                                    4,
                                                                  ),
                                                              border: isSelected
                                                                  ? (isSplitPart
                                                                        ? Border.all(
                                                                            color: Colors.amber.withValues(
                                                                              alpha: 0.5,
                                                                            ),
                                                                            width:
                                                                                0.7,
                                                                          )
                                                                        : null)
                                                                  : Border.all(
                                                                      color: Colors
                                                                          .orange
                                                                          .withValues(
                                                                            alpha:
                                                                                0.45,
                                                                          ),
                                                                      width:
                                                                          0.7,
                                                                    ),
                                                            ),
                                                            child: Text(
                                                              isSelected &&
                                                                      effectiveOrder !=
                                                                          null
                                                                  ? '#$effectiveOrder'
                                                                  : 'Excluido',
                                                              style: TextStyle(
                                                                fontSize:
                                                                    isSelected
                                                                    ? 10
                                                                    : 9.5,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                                color:
                                                                    isSelected
                                                                    ? (isSplitPart
                                                                          ? (isDark
                                                                                ? Colors.amberAccent.shade100
                                                                                : Colors.amber.shade900)
                                                                          : (isDark
                                                                                ? Colors.white70
                                                                                : Colors.black87))
                                                                    : (isDark
                                                                          ? Colors.orange.shade200
                                                                          : Colors.orange.shade900),
                                                              ),
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            width: 6,
                                                          ),
                                                          Opacity(
                                                            opacity: isSelected
                                                                ? 1.0
                                                                : 0.5,
                                                            child: _badge(
                                                              art.categoria,
                                                              art.color,
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            width: 8,
                                                          ),
                                                          Expanded(
                                                            child: Column(
                                                              crossAxisAlignment:
                                                                  CrossAxisAlignment
                                                                      .start,
                                                              mainAxisSize:
                                                                  MainAxisSize
                                                                      .min,
                                                              children: [
                                                                Row(
                                                                  children: [
                                                                    Flexible(
                                                                      child: Text(
                                                                        art.nombre,
                                                                        style: TextStyle(
                                                                          fontSize:
                                                                              11.5,
                                                                          fontWeight:
                                                                              FontWeight.w600,
                                                                          fontFamily:
                                                                              'Consolas, monospace',
                                                                          color:
                                                                              isSelected
                                                                              ? null
                                                                              : (isDark
                                                                                    ? Colors.white38
                                                                                    : Colors.black38),
                                                                          decoration:
                                                                              isSelected
                                                                              ? null
                                                                              : TextDecoration.lineThrough,
                                                                        ),
                                                                        overflow:
                                                                            TextOverflow.ellipsis,
                                                                      ),
                                                                    ),
                                                                    if (isSplitPart) ...[
                                                                      const SizedBox(
                                                                        width:
                                                                            6,
                                                                      ),
                                                                      Container(
                                                                        padding: const EdgeInsets.symmetric(
                                                                          horizontal:
                                                                              5,
                                                                          vertical:
                                                                              1.5,
                                                                        ),
                                                                        decoration: BoxDecoration(
                                                                          color: Colors.amber.withValues(
                                                                            alpha:
                                                                                isDark
                                                                                ? 0.18
                                                                                : 0.14,
                                                                          ),
                                                                          borderRadius:
                                                                              BorderRadius.circular(
                                                                                4,
                                                                              ),
                                                                          border: Border.all(
                                                                            color: Colors.amber.withValues(
                                                                              alpha: 0.45,
                                                                            ),
                                                                            width:
                                                                                0.7,
                                                                          ),
                                                                        ),
                                                                        child: Text(
                                                                          art.isSplitTable
                                                                              ? 'P${art.splitPart} · split_file'
                                                                              : 'P${art.splitPart} · lote',
                                                                          style: TextStyle(
                                                                            fontSize:
                                                                                9.5,
                                                                            fontWeight:
                                                                                FontWeight.w700,
                                                                            color:
                                                                                isDark
                                                                                ? Colors.amberAccent.shade100
                                                                                : Colors.amber.shade900,
                                                                          ),
                                                                        ),
                                                                      ),
                                                                    ],
                                                                  ],
                                                                ),
                                                                if (isSplitPart &&
                                                                    tablesSummary
                                                                        .isNotEmpty)
                                                                  Padding(
                                                                    padding:
                                                                        const EdgeInsets.only(
                                                                          top:
                                                                              1.5,
                                                                        ),
                                                                    child: Text(
                                                                      tablesSummary,
                                                                      style: TextStyle(
                                                                        fontSize:
                                                                            10,
                                                                        color:
                                                                            isDark
                                                                            ? Colors.white54
                                                                            : Colors.black54,
                                                                        decoration:
                                                                            isSelected
                                                                            ? null
                                                                            : TextDecoration.lineThrough,
                                                                      ),
                                                                      overflow:
                                                                          TextOverflow
                                                                              .ellipsis,
                                                                    ),
                                                                  ),
                                                              ],
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            width: 6,
                                                          ),
                                                          IconButton(
                                                            key: ValueKey(
                                                              'push_open_artifact_${art.selectionKey}',
                                                            ),
                                                            icon: const Icon(
                                                              Icons
                                                                  .open_in_new_rounded,
                                                              size: 15,
                                                            ),
                                                            tooltip:
                                                                art.categoria ==
                                                                    'RSQL'
                                                                ? 'Abrir YAML en visor'
                                                                : 'Abrir en editor de SQL',
                                                            visualDensity:
                                                                VisualDensity
                                                                    .compact,
                                                            color: Colors
                                                                .teal
                                                                .shade300,
                                                            onPressed: () =>
                                                                _openArtifactInEditor(
                                                                  art,
                                                                ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  );
                                                },
                                              ),
                                            );
                                          },
                                        ),
                                      if (allArtifacts.isNotEmpty) ...[
                                        const SizedBox(height: 6),
                                        InkWell(
                                          onTap: _executing
                                              ? null
                                              : () => setState(
                                                  () => _saveExclusionsToTicket =
                                                      !_saveExclusionsToTicket,
                                                ),
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 2,
                                            ),
                                            child: Row(
                                              children: [
                                                SizedBox(
                                                  width: 26,
                                                  height: 26,
                                                  child: Checkbox(
                                                    key: const ValueKey(
                                                      'push_save_exclusions_checkbox',
                                                    ),
                                                    value:
                                                        _saveExclusionsToTicket,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    materialTapTargetSize:
                                                        MaterialTapTargetSize
                                                            .shrinkWrap,
                                                    onChanged: _executing
                                                        ? null
                                                        : (v) => setState(
                                                            () =>
                                                                _saveExclusionsToTicket =
                                                                    v ?? false,
                                                          ),
                                                  ),
                                                ),
                                                const SizedBox(width: 6),
                                                Expanded(
                                                  child: Text(
                                                    'Guardar exclusiones en el ticket al hacer push',
                                                    style: TextStyle(
                                                      fontSize: 11.2,
                                                      color: isDark
                                                          ? Colors.white70
                                                          : Colors.black87,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                );
                              },
                            ),

                            const SizedBox(height: 16),

                            // Mensaje de Commit editable
                            Text(
                              'Mensaje de Commit',
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            TextFormField(
                              controller: _commitMsgCtrl,
                              enabled: !_executing,
                              maxLines: 2,
                              style: const TextStyle(fontSize: 12.5),
                              decoration: InputDecoration(
                                filled: true,
                                fillColor: inputBg,
                                hintText: 'hotfix: descripción de cambios...',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: BorderSide(color: borderColor),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: BorderSide(color: borderColor),
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                              ),
                            ),

                            if (_executing && _stepStatus.isNotEmpty) ...[
                              const SizedBox(height: 14),
                              Row(
                                children: [
                                  const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      _stepStatus,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.greenAccent.shade700,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],

                            if (_completed && _successMessage != null) ...[
                              const SizedBox(height: 14),
                              Container(
                                key: const ValueKey('push_success_banner'),
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.green.shade900.withValues(
                                    alpha: isDark ? 0.24 : 0.10,
                                  ),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: Colors.green.shade600.withValues(
                                      alpha: 0.55,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.check_circle_rounded,
                                      color: isDark
                                          ? Colors.greenAccent.shade400
                                          : Colors.green.shade700,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _successMessage!,
                                        style: TextStyle(
                                          color: isDark
                                              ? Colors.greenAccent.shade200
                                              : Colors.green.shade800,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    TextButton.icon(
                                      key: const ValueKey(
                                        'push_open_publish_btn',
                                      ),
                                      style: TextButton.styleFrom(
                                        foregroundColor: isDark
                                            ? Colors.greenAccent.shade200
                                            : Colors.green.shade800,
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6,
                                        ),
                                      ),
                                      onPressed: _openPublishFolder,
                                      icon: const Icon(
                                        Icons.folder_open_rounded,
                                        size: 16,
                                      ),
                                      label: const Text(
                                        'Abrir publish/',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],

                            if (_errorMessage != null) ...[
                              const SizedBox(height: 14),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.red.shade900.withValues(
                                    alpha: 0.2,
                                  ),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: Colors.red.shade700.withValues(
                                      alpha: 0.5,
                                    ),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Icon(
                                          _isAuthError
                                              ? Icons.lock_person_rounded
                                              : Icons.error_outline_rounded,
                                          color: Colors.red.shade400,
                                          size: 18,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            _errorMessage!,
                                            style: TextStyle(
                                              color: Colors.red.shade300,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (_isAuthError) ...[
                                      const SizedBox(height: 10),
                                      Align(
                                        alignment: Alignment.centerRight,
                                        child: FilledButton.icon(
                                          style: FilledButton.styleFrom(
                                            backgroundColor:
                                                Colors.amber.shade800,
                                            foregroundColor: Colors.white,
                                            visualDensity:
                                                VisualDensity.compact,
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(7),
                                            ),
                                          ),
                                          onPressed: _executing
                                              ? null
                                              : () => _openAuthRecoveryAndRetry(
                                                  errorDetail: _errorMessage,
                                                  retryAfterAuth: true,
                                                ),
                                          icon: const Icon(
                                            Icons.login_rounded,
                                            size: 16,
                                          ),
                                          label: const Text(
                                            'Autenticar y Reintentar Push',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],

                            // Mini-terminal de comandos Git ejecutados
                            if (_commandLogs.isNotEmpty || _executing) ...[
                              const SizedBox(height: 16),
                              GitTerminalConsole(
                                logs: _commandLogs,
                                title: 'Terminal Git — Registro de Push',
                                onClear: _executing
                                    ? null
                                    : () =>
                                          setState(() => _commandLogs.clear()),
                              ),
                            ],
                          ],
                        ),
                ),
              ),

              // Footer
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  color: headerBg,
                  border: Border(
                    top: BorderSide(color: borderColor, width: 0.8),
                  ),
                ),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (_completed)
                      OutlinedButton.icon(
                        key: const ValueKey('push_done_btn'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: isDark
                              ? Colors.tealAccent.shade200
                              : Colors.teal.shade700,
                          side: BorderSide(
                            color: isDark
                                ? Colors.tealAccent.shade200.withValues(
                                    alpha: 0.5,
                                  )
                                : Colors.teal.shade700.withValues(alpha: 0.6),
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        onPressed: _isBusy
                            ? null
                            : () => _closeDialog(_completedTicket),
                        icon: const Icon(Icons.check_circle_rounded, size: 18),
                        label: const Text('Listo'),
                      )
                    else
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        onPressed: _handleCancelOrClose,
                        child: Text(
                          _isBusy ? 'Cancelar operación' : 'Cancelar',
                        ),
                      ),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.green.shade700,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed:
                          (_isBusy ||
                              _selectedArtifactKeys.isEmpty ||
                              !_hasValidTargetBranch)
                          ? null
                          : () => _executeGenerateAndPush(),
                      icon: _executing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.cloud_upload_rounded, size: 18),
                      label: const Text('Generar Scripts y Hacer Push'),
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

  Widget _buildBranchSelectorSection({
    required bool isDark,
    required Color borderColor,
    required ColorScheme cs,
  }) {
    final selectedOption = _availableBranches
        .where((b) => b.name == _currentBranch)
        .firstOrNull;
    final checkedOutIsProtected =
        _checkedOutBranch != null &&
        GitService.isProtectedBranch(_checkedOutBranch!);
    final branchCheck = _branchTicketCheck;
    final isOtherTicketBranch =
        _hasValidTargetBranch && branchCheck.belongsToOtherTicket;
    final canSelectBranch =
        !_isBusy && !_loadingBranches && _availableBranches.isNotEmpty;
    final canPull =
        !_isBusy &&
        !_loadingBranches &&
        _hasValidTargetBranch &&
        (_localPath.isNotEmpty || widget.branchPuller != null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.alt_route_rounded,
              size: 14,
              color: Colors.teal.shade400,
            ),
            const SizedBox(width: 6),
            Text(
              'Rama destino para push:',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: isDark ? Colors.white : Colors.black87,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '(${_availableBranches.length} disponible${_availableBranches.length == 1 ? '' : 's'})',
              style: TextStyle(
                fontSize: 10.5,
                color: isDark ? Colors.white54 : Colors.black54,
              ),
            ),
            const Spacer(),
            if (_loadingBranches)
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: InkWell(
                key: const ValueKey('push_branch_dropdown'),
                onTap: canSelectBranch
                    ? () => _openBranchPickerDialog(
                        isDark: isDark,
                        borderColor: borderColor,
                        cs: cs,
                      )
                    : null,
                borderRadius: BorderRadius.circular(7),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF101318) : Colors.white,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color:
                          isOtherTicketBranch ||
                              (selectedOption == null && checkedOutIsProtected)
                          ? Colors.amber.withValues(alpha: 0.75)
                          : borderColor,
                      width: isOtherTicketBranch ? 1.2 : 1.0,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.search_rounded,
                        size: 14,
                        color: isDark ? Colors.white54 : Colors.black45,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: selectedOption != null
                            ? Text(
                                selectedOption.name,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontFamily: 'Consolas, monospace',
                                  fontWeight: selectedOption.isCurrent
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  color: isDark ? Colors.white : Colors.black87,
                                ),
                              )
                            : Text(
                                _availableBranches.isEmpty
                                    ? 'Sin ramas disponibles (master/main excluidas)'
                                    : 'Buscar o seleccionar una rama destino...',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: isDark
                                      ? Colors.white38
                                      : Colors.black45,
                                ),
                              ),
                      ),
                      if (selectedOption != null) ...[
                        if (selectedOption.isCurrent) ...[
                          const SizedBox(width: 6),
                          _branchChip('actual', Colors.green),
                        ],
                        const SizedBox(width: 4),
                        _branchChip(
                          selectedOption.scopeLabel,
                          selectedOption.isLocal && selectedOption.isRemote
                              ? Colors.blue
                              : (selectedOption.isLocal
                                    ? Colors.indigo
                                    : Colors.amber),
                        ),
                      ],
                      const SizedBox(width: 6),
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 17,
                        color: canSelectBranch
                            ? (isDark ? Colors.white70 : Colors.black54)
                            : (isDark ? Colors.white24 : Colors.black26),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Tooltip(
              message: _hasValidTargetBranch
                  ? 'Actualizar la rama $_currentBranch desde origin (git pull)'
                  : 'Selecciona una rama válida para hacer pull',
              child: OutlinedButton.icon(
                key: const ValueKey('push_pull_branch_btn'),
                onPressed: canPull ? _pullSelectedBranch : null,
                icon: _pullingBranch
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.download_rounded, size: 14),
                label: Text(
                  _pullingBranch ? 'Pull...' : 'Pull',
                  style: const TextStyle(fontSize: 11),
                ),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(7),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Tooltip(
              message: 'Actualizar lista de ramas desde origin (git fetch)',
              child: IconButton(
                key: const ValueKey('push_refresh_branches_btn'),
                onPressed: (_isBusy || _loadingBranches)
                    ? null
                    : () => _refreshBranches(fetchRemote: true),
                icon: const Icon(Icons.refresh_rounded, size: 17),
                visualDensity: VisualDensity.compact,
                style: IconButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(7),
                    side: BorderSide(color: borderColor),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (isOtherTicketBranch) ...[
          const SizedBox(height: 8),
          Container(
            key: const ValueKey('push_wrong_ticket_branch_banner'),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.amber.shade900.withValues(alpha: 0.30)
                  : Colors.amber.shade50.withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isDark
                    ? Colors.amber.shade700.withValues(alpha: 0.65)
                    : Colors.amber.shade300.withValues(alpha: 0.8),
                width: 0.9,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 16,
                  color: isDark ? Colors.amber.shade200 : Colors.amber.shade900,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'La rama "$_currentBranch" pertenece a otro ticket '
                    '(${branchCheck.detectedBranchTicketToken ?? 'otro'}). '
                    'El ticket actual es #${widget.ticket.numeroSolicitud} '
                    '(sugerida: ${branchCheck.suggestedBranchName}).',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: isDark
                          ? Colors.amber.shade100
                          : Colors.amber.shade900,
                      height: 1.25,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  key: const ValueKey('push_banner_create_branch_btn'),
                  onPressed: (_isBusy || _loadingBranches)
                      ? null
                      : _openCreateHotfixBranchFlow,
                  icon: const Icon(Icons.add_rounded, size: 14),
                  label: const Text(
                    'Crear nueva rama',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                  ),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: isDark
                        ? Colors.amber.shade100
                        : Colors.amber.shade900,
                    side: BorderSide(
                      color: isDark
                          ? Colors.amber.shade600.withValues(alpha: 0.8)
                          : Colors.amber.shade700.withValues(alpha: 0.7),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(7),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (checkedOutIsProtected) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(
                Icons.shield_outlined,
                size: 13,
                color: Colors.amber.shade600,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  'El clon está en "$_checkedOutBranch" (excluida por seguridad). Selecciona una rama de trabajo para hacer push.',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: Colors.amber.shade700,
                  ),
                ),
              ),
            ],
          ),
        ] else if (_availableBranches.isEmpty &&
            (_localPath.isNotEmpty || widget.branchesLoader != null) &&
            !_loadingBranches) ...[
          const SizedBox(height: 6),
          Text(
            'No se encontraron ramas disponibles (master y main están excluidas). Crea una rama hotfix o pulsa actualizar.',
            style: TextStyle(fontSize: 10.5, color: Colors.amber.shade700),
          ),
        ],
        if (_branchesError != null && _branchesError!.isNotEmpty) ...[
          const SizedBox(height: 5),
          Text(
            'Aviso al consultar remoto: $_branchesError',
            style: TextStyle(fontSize: 10.5, color: cs.error),
          ),
        ],
      ],
    );
  }

  Future<void> _openBranchPickerDialog({
    required bool isDark,
    required Color borderColor,
    required ColorScheme cs,
  }) async {
    final selected = await showFloatingDialog<String>(
      context,
      (ctx, close) => _BranchPickerDialog(
        branches: _availableBranches,
        currentBranch: _currentBranch,
        ticketNumber: widget.ticket.numeroSolicitud,
        isDark: isDark,
        borderColor: borderColor,
        colorScheme: cs,
        onClose: close,
      ),
    );

    if (selected != null && mounted) {
      setState(() {
        _currentBranch = selected;
        _errorMessage = null;
      });
    }
  }

  Widget _branchChip(String label, MaterialColor color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.7),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          color: color.shade300,
        ),
      ),
    );
  }

  Widget _badge(String label, MaterialColor color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.shade700.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: color.shade500.withValues(alpha: 0.35),
          width: 0.8,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color.shade300,
        ),
      ),
    );
  }

  void _openScriptEditor({
    String? filePath,
    String? scriptName,
    String? initialCode,
    String language = 'plsql',
  }) {
    final lowerName = scriptName?.toLowerCase() ?? '';
    final lowerPath = filePath?.toLowerCase() ?? '';
    final isYaml =
        language == 'yaml' ||
        lowerName.endsWith('.yaml') ||
        lowerName.endsWith('.yml') ||
        lowerName.contains('.yaml ') ||
        lowerName.contains('.yml ') ||
        lowerPath.endsWith('.yaml') ||
        lowerPath.endsWith('.yml');
    final effectiveLang = isYaml ? 'yaml' : language;

    ScriptCodeEditorDialog.show(
      context,
      title:
          'Visor / Editor ${effectiveLang == 'yaml' ? 'YAML' : 'SQL'}: ${scriptName ?? (filePath != null ? filePath.split(Platform.pathSeparator).last : 'Script')}',
      initialFilePath: filePath,
      initialCode: initialCode,
      scriptName: scriptName,
      language: effectiveLang,
      themeColor: effectiveLang == 'yaml'
          ? Colors.deepOrange.shade600
          : Colors.teal.shade600,
      icon: effectiveLang == 'yaml'
          ? Icons.data_object_rounded
          : Icons.code_rounded,
      onSave: (newCode, savedPath, name) {
        if (savedPath != null && File(savedPath).existsSync()) {
          try {
            File(savedPath).writeAsStringSync(newCode, encoding: utf8);
            AppToast.success('Script actualizado en disco');
          } catch (e) {
            AppToast.error('Error guardando archivo: $e');
          }
        }
      },
    );
  }

  Future<void> _openArtifactInEditor(_ArtifactItem item) async {
    // ── Caso especial RSQL (.yaml) ───────────────────────────────────────────
    // 1) Si ya se generó el .sql en esta sesión (_exportedFiles), abrir la
    //    parte exacta recién exportada (respetando splitPart P1/P2/P3).
    // 2) Antes de exportar, NO escanear _localPath por subcadenas (evita abrir
    //    un .sql antiguo o de otra parte); mostrar el YAML del ticket filtrado
    //    a la parte correspondiente si tiene split_file.
    if (item.categoria == 'RSQL') {
      final matchExported = _exportedFiles.where(
        (e) =>
            e.categoria.toUpperCase() == 'RSQL' &&
            PushHotfixDialog.matchesExportedRsqlFile(
              e.nombreArchivo,
              artifactName: item.nombre,
              splitPart: item.splitPart,
            ),
      );
      if (matchExported.isNotEmpty) {
        final f = File(matchExported.first.rutaCompleta);
        if (f.existsSync()) {
          _openScriptEditor(
            filePath: f.path,
            scriptName: matchExported.first.nombreArchivo,
            language: 'plsql',
          );
          return;
        }
      }

      final hasExt = RegExp(
        r'\.(yaml|yml)$',
        caseSensitive: false,
      ).hasMatch(item.nombre.trim());
      final baseYamlName = hasExt
          ? item.nombre.trim()
          : '${item.nombre.trim()}.yaml';
      final displayName = item.splitPart != null
          ? '$baseYamlName (P${item.splitPart}/${item.totalParts})'
          : baseYamlName;

      final rawYaml = item.contenidoDirecto ?? '';
      if (rawYaml.trim().isNotEmpty) {
        final previewYaml = PushHotfixDialog.buildRsqlPreviewYaml(
          rawYaml,
          splitPart: item.splitPart,
        );
        _openScriptEditor(
          scriptName: displayName,
          initialCode: previewYaml,
          language: 'yaml',
        );
        return;
      }

      _openScriptEditor(
        scriptName: displayName,
        initialCode:
            '# Artefacto RSQL: $displayName\n# Sin contenido YAML guardado en el ticket.',
        language: 'yaml',
      );
      return;
    }

    final rawLower = item.nombre.trim().toLowerCase();
    final normalizedBase = DeployTicketOrderItem.normalizeNameForIdentity(
      item.categoria,
      item.nombre,
    ).replaceAll(RegExp(r'\s+'), '_');
    final searchToken = normalizedBase;

    bool matchesGeneratedFileName(String fileName) {
      final lower = fileName.toLowerCase();
      return lower == rawLower ||
          lower.contains(rawLower) ||
          (searchToken.isNotEmpty && lower.contains(searchToken));
    }

    // Si ya existe un archivo en disco generado para este artefacto
    if (_localPath.isNotEmpty && Directory(_localPath).existsSync()) {
      // 1. Buscar si coincide en _exportedFiles
      final matchExported = _exportedFiles.where(
        (e) => matchesGeneratedFileName(e.nombreArchivo),
      );
      if (matchExported.isNotEmpty) {
        final f = File(matchExported.first.rutaCompleta);
        if (f.existsSync()) {
          _openScriptEditor(
            filePath: f.path,
            scriptName: matchExported.first.nombreArchivo,
          );
          return;
        }
      }

      // 2. Buscar si existe en la carpeta local directamente
      try {
        final dir = Directory(_localPath);
        final list = dir.listSync();
        for (final entity in list) {
          if (entity is File) {
            final fileName = entity.path.split(Platform.pathSeparator).last;
            if (matchesGeneratedFileName(fileName)) {
              _openScriptEditor(filePath: entity.path, scriptName: fileName);
              return;
            }
          }
        }
      } catch (_) {}
    }

    // Si tiene contenido directo (SQL, BLK)
    if (item.contenidoDirecto != null && item.contenidoDirecto!.isNotEmpty) {
      _openScriptEditor(
        scriptName: item.nombre,
        initialCode: item.contenidoDirecto,
      );
      return;
    }

    // Si es una regla de negocio RN, consultar el servicio
    if (item.categoria == 'RN') {
      final dbOrigen = (widget.ticket.database?.trim().isNotEmpty == true)
          ? widget.ticket.database!.trim()
          : 'Desa';
      final usuario = widget.ticket.usuarioActualiza?.trim().isNotEmpty == true
          ? widget.ticket.usuarioActualiza!.trim()
          : (widget.ticket.usuarioCrea.trim().isNotEmpty
                ? widget.ticket.usuarioCrea.trim()
                : 'usuario');

      AppToast.info('Cargando regla de negocio ${item.nombre}...');
      try {
        final proc = await SirwebService().obtenerProcedimiento(
          item.nombre,
          ambiente: dbOrigen,
        );
        final code = BackupService.buildDynamicScript(
          proc,
          dbOrigen,
          usuario.toUpperCase(),
        );
        if (!mounted) return;
        _openScriptEditor(scriptName: '${item.nombre}.sql', initialCode: code);
        return;
      } catch (e) {
        if (!mounted) return;
        AppToast.warning('No se pudo obtener online, abriendo plantilla...');
        _openScriptEditor(
          scriptName: '${item.nombre}.sql',
          initialCode:
              '-- Procedimiento Dinámico: ${item.nombre}\n-- Ambiente: $dbOrigen\n-- No se pudo obtener el contenido desde el servidor ($e)',
        );
        return;
      }
    }

    // Default: abrir editor con cabecera informativa
    final hasExtension = RegExp(
      r'\.[a-zA-Z0-9_]+$',
    ).hasMatch(item.nombre.trim());
    final defaultExt = item.categoria == 'RSQL' ? '.yaml' : '.sql';
    final resolvedName = hasExtension
        ? item.nombre.trim()
        : '${item.nombre.trim()}$defaultExt';

    _openScriptEditor(
      scriptName: resolvedName,
      initialCode:
          '-- Artefacto: ${item.nombre} (${item.categoria})\n-- Se generará en ${_localPath.isNotEmpty ? _localPath : "directorio local"} durante el Push.',
    );
  }

  List<_ArtifactItem> _collectArtifacts() {
    final bucketsByKey = <String, List<_ArtifactItem>>{};
    final rsqlByBaseKey = <String, _ArtifactItem>{};
    final rsqlConfigCache = <String, ReverseSqlConfig>{};

    ReverseSqlConfig getRsqlConfig(_ArtifactItem base) {
      return rsqlConfigCache.putIfAbsent(base.nombre, () {
        final raw = base.contenidoDirecto ?? '';
        if (raw.trim().isEmpty) return ReverseSqlConfig();
        try {
          return ReverseSqlConfig.parseYaml(raw);
        } catch (_) {
          return ReverseSqlConfig();
        }
      });
    }

    void addStrings(List<String> items, String category, MaterialColor color) {
      var idx = 0;
      for (final item in items) {
        final name = item.trim();
        if (name.isEmpty) continue;
        final idKey =
            '$category::${DeployTicketOrderItem.normalizeNameForIdentity(category, name)}';
        bucketsByKey
            .putIfAbsent(idKey, () => [])
            .add(_ArtifactItem(name, category, color, categoryIndex: idx));
        idx++;
      }
    }

    void addScripts(
      List<DeployTicketScript> items,
      String category,
      MaterialColor color,
    ) {
      var idx = 0;
      for (final item in items) {
        final name = item.nombre.trim();
        if (name.isEmpty) continue;
        final idKey =
            '$category::${DeployTicketOrderItem.normalizeNameForIdentity(category, name)}';
        final art = _ArtifactItem(
          name,
          category,
          color,
          categoryIndex: idx,
          contenidoDirecto: item.contenido,
        );
        if (category == 'RSQL') {
          rsqlByBaseKey.putIfAbsent(idKey, () => art);
        } else {
          bucketsByKey.putIfAbsent(idKey, () => []).add(art);
        }
        idx++;
      }
    }

    addStrings(widget.ticket.reglasNegocio, 'RN', Colors.blue);
    addStrings(widget.ticket.procedimientos, 'PROC', Colors.deepOrange);
    addStrings(widget.ticket.paquetes, 'PCK', Colors.purple);
    addStrings(widget.ticket.funciones, 'FUN', Colors.teal);
    addScripts(widget.ticket.sql, 'SQL', Colors.amber);
    addScripts(widget.ticket.reverseSql, 'RSQL', Colors.deepOrange);
    addStrings(widget.ticket.objetos, 'OBJ', Colors.indigo);
    addStrings(widget.ticket.triggers, 'TRG', Colors.cyan);
    addScripts(widget.ticket.bloqueLogico, 'BLK', Colors.pink);

    final ordered = <_ArtifactItem>[];
    for (final orderItem in widget.ticket.resolvedExecutionOrder()) {
      final cat = orderItem.categoria.trim().toUpperCase();
      if (cat == 'RSQL') {
        final base = rsqlByBaseKey[orderItem.baseIdentityKey];
        if (base == null) continue;
        if (orderItem.splitPart != null) {
          final cfg = getRsqlConfig(base);
          final groups = cfg.fileGroups;
          final partIdx = orderItem.splitPart! - 1;
          final groupTables = (partIdx >= 0 && partIdx < groups.length)
              ? groups[partIdx]
              : const <ReverseSqlTableConfig>[];
          final isSplitTable =
              groupTables.length == 1 && groupTables.first.splitFile == true;
          ordered.add(
            base.copyWith(
              nuOrden: orderItem.nuOrden,
              splitPart: orderItem.splitPart,
              totalParts: groups.isEmpty ? 1 : groups.length,
              isSplitTable: isSplitTable,
              groupTables: groupTables.map((t) => t.name).toList(),
              initiallyExcluded: orderItem.excluido,
            ),
          );
        } else {
          ordered.add(
            base.copyWith(
              nuOrden: orderItem.nuOrden,
              initiallyExcluded: orderItem.excluido,
            ),
          );
        }
        continue;
      }

      final bucket = bucketsByKey[orderItem.baseIdentityKey];
      if (bucket != null && bucket.isNotEmpty) {
        final matched = bucket.removeAt(0);
        ordered.add(
          matched.copyWith(
            nuOrden: orderItem.nuOrden,
            initiallyExcluded: orderItem.excluido,
          ),
        );
      }
    }

    return ordered;
  }
}

class _ArtifactItem {
  final String nombre;
  final String categoria;
  final MaterialColor color;
  final int categoryIndex;
  final int nuOrden;
  final String? contenidoDirecto;
  final int? splitPart;
  final int totalParts;
  final bool isSplitTable;
  final List<String> groupTables;
  final bool initiallyExcluded;

  const _ArtifactItem(
    this.nombre,
    this.categoria,
    this.color, {
    this.categoryIndex = 0,
    this.nuOrden = 1,
    this.contenidoDirecto,
    this.splitPart,
    this.totalParts = 1,
    this.isSplitTable = false,
    this.groupTables = const [],
    this.initiallyExcluded = false,
  });

  _ArtifactItem copyWith({
    int? nuOrden,
    int? splitPart,
    int? totalParts,
    bool? isSplitTable,
    List<String>? groupTables,
    bool? initiallyExcluded,
  }) => _ArtifactItem(
    nombre,
    categoria,
    color,
    categoryIndex: categoryIndex,
    nuOrden: nuOrden ?? this.nuOrden,
    contenidoDirecto: contenidoDirecto,
    splitPart: splitPart ?? this.splitPart,
    totalParts: totalParts ?? this.totalParts,
    isSplitTable: isSplitTable ?? this.isSplitTable,
    groupTables: groupTables ?? this.groupTables,
    initiallyExcluded: initiallyExcluded ?? this.initiallyExcluded,
  );

  String get selectionKey => splitPart != null
      ? '$categoria::$categoryIndex::$nombre#P$splitPart'
      : '$categoria::$categoryIndex::$nombre';

  String get orderIdentityKey {
    final base =
        '$categoria::${DeployTicketOrderItem.normalizeNameForIdentity(categoria, nombre)}';
    return (categoria == 'RSQL' && splitPart != null)
        ? '$base#P$splitPart'
        : base;
  }
}

class _BranchPickerDialog extends StatefulWidget {
  final List<GitBranchOption> branches;
  final String currentBranch;
  final String ticketNumber;
  final bool isDark;
  final Color borderColor;
  final ColorScheme colorScheme;
  final void Function([String? result]) onClose;

  const _BranchPickerDialog({
    required this.branches,
    required this.currentBranch,
    required this.ticketNumber,
    required this.isDark,
    required this.borderColor,
    required this.colorScheme,
    required this.onClose,
  });

  @override
  State<_BranchPickerDialog> createState() => _BranchPickerDialogState();
}

class _BranchPickerDialogState extends State<_BranchPickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _scopeFilter = 'all'; // 'all' | 'local' | 'remote'

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Widget _branchChip(String label, MaterialColor color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.7),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          color: color.shade300,
        ),
      ),
    );
  }

  Widget _buildFilterChip(String id, String label, int count) {
    final active = _scopeFilter == id;
    final cs = widget.colorScheme;
    return InkWell(
      key: ValueKey('push_branch_scope_$id'),
      onTap: () => setState(() => _scopeFilter = id),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: active
              ? cs.primary.withValues(alpha: 0.18)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: active ? cs.primary : widget.borderColor),
        ),
        child: Text(
          '$label ($count)',
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active
                ? cs.primary
                : (widget.isDark ? Colors.white70 : Colors.black87),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.isDark;
    final borderColor = widget.borderColor;
    final cs = widget.colorScheme;

    final query = _searchCtrl.text.trim().toLowerCase();
    final filtered = widget.branches.where((b) {
      if (_scopeFilter == 'local' && !b.isLocal) return false;
      if (_scopeFilter == 'remote' && !b.isRemote) return false;
      if (query.isEmpty) return true;
      return b.name.toLowerCase().contains(query);
    }).toList();

    final localCount = widget.branches.where((b) => b.isLocal).length;
    final remoteCount = widget.branches.where((b) => b.isRemote).length;

    final bg = isDark ? const Color(0xFF15181E) : Colors.white;
    final headerBg = isDark ? const Color(0xFF1B1F27) : Colors.grey.shade50;

    return Dialog(
      backgroundColor: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: borderColor),
      ),
      child: SizedBox(
        width: 540,
        height: 480,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: headerBg,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(12),
                ),
                border: Border(bottom: BorderSide(color: borderColor)),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.alt_route_rounded,
                    size: 17,
                    color: Colors.teal.shade400,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Seleccionar rama destino (${filtered.length}/${widget.branches.length})',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => widget.onClose(),
                    icon: const Icon(Icons.close_rounded, size: 18),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    key: const ValueKey('push_branch_search_input'),
                    controller: _searchCtrl,
                    autofocus: true,
                    style: TextStyle(
                      fontSize: 12,
                      fontFamily: 'Consolas, monospace',
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search_rounded, size: 16),
                      suffixIcon: query.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear_rounded, size: 15),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() {});
                              },
                            )
                          : null,
                      hintText:
                          'Buscar rama por nombre (ej. hf_, ${widget.ticketNumber})...',
                      hintStyle: TextStyle(
                        fontSize: 11.5,
                        color: isDark ? Colors.white38 : Colors.black45,
                      ),
                      filled: true,
                      fillColor: isDark
                          ? const Color(0xFF101318)
                          : Colors.grey.shade50,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: borderColor),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: borderColor),
                      ),
                    ),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) {
                      if (filtered.length == 1) {
                        widget.onClose(filtered.first.name);
                      }
                    },
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _buildFilterChip('all', 'Todas', widget.branches.length),
                      _buildFilterChip('local', 'Locales', localCount),
                      _buildFilterChip('remote', 'Remotas', remoteCount),
                    ],
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: borderColor),
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'No hay ramas que coincidan con "$query".',
                          style: TextStyle(
                            fontSize: 12,
                            fontStyle: FontStyle.italic,
                            color: isDark ? Colors.white54 : Colors.black54,
                          ),
                        ),
                      ),
                    )
                  : ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => Divider(
                        height: 1,
                        color: borderColor.withValues(alpha: 0.45),
                      ),
                      itemBuilder: (context, idx) {
                        final opt = filtered[idx];
                        final isSelected = opt.name == widget.currentBranch;
                        return InkWell(
                          key: ValueKey('push_branch_option_${opt.name}'),
                          onTap: () => widget.onClose(opt.name),
                          child: Container(
                            color: isSelected
                                ? cs.primary.withValues(alpha: 0.12)
                                : Colors.transparent,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 9,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  isSelected
                                      ? Icons.check_circle_rounded
                                      : Icons.alt_route_rounded,
                                  size: 15,
                                  color: isSelected
                                      ? cs.primary
                                      : (isDark
                                            ? Colors.white38
                                            : Colors.black38),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    opt.name,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontFamily: 'Consolas, monospace',
                                      fontWeight: (opt.isCurrent || isSelected)
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: isDark
                                          ? Colors.white
                                          : Colors.black87,
                                    ),
                                  ),
                                ),
                                if (opt.isCurrent) ...[
                                  const SizedBox(width: 6),
                                  _branchChip('actual', Colors.green),
                                ],
                                const SizedBox(width: 4),
                                _branchChip(
                                  opt.scopeLabel,
                                  opt.isLocal && opt.isRemote
                                      ? Colors.blue
                                      : (opt.isLocal
                                            ? Colors.indigo
                                            : Colors.amber),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _WrongBranchAction { cancel, createNewBranch, pushSelected }

class _WrongHotfixBranchDialog extends StatelessWidget {
  final HotfixBranchTicketCheck check;
  final String ticketNumeroSolicitud;
  final void Function([_WrongBranchAction? result]) onClose;

  const _WrongHotfixBranchDialog({
    required this.check,
    required this.ticketNumeroSolicitud,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final bg = isDark ? cs.surfaceContainerHigh : cs.surface;
    final borderColor = cs.outlineVariant.withValues(
      alpha: isDark ? 0.35 : 0.6,
    );

    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          key: const ValueKey('push_wrong_ticket_branch_dialog'),
          width: 510,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: borderColor, width: 1.0),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.12),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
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
                      const Color(0xFFD97706),
                      Color.lerp(
                            const Color(0xFFD97706),
                            isDark ? Colors.black : const Color(0xFF78350F),
                            0.38,
                          ) ??
                          const Color(0xFF92400E),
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
                          width: 1.6,
                        ),
                      ),
                      child: const Icon(
                        Icons.warning_amber_rounded,
                        size: 24,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Rama Hotfix de Otro Ticket',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.25,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'La rama seleccionada no corresponde a este ticket',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.88),
                              fontSize: 12,
                              height: 1.25,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      color: Colors.white70,
                      tooltip: 'Cancelar',
                      splashRadius: 18,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                      onPressed: () => onClose(_WrongBranchAction.cancel),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: isDark
                            ? Colors.amber.shade900.withValues(alpha: 0.28)
                            : Colors.amber.shade50.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: isDark
                              ? Colors.amber.shade700.withValues(alpha: 0.6)
                              : Colors.amber.shade300.withValues(alpha: 0.75),
                          width: 0.9,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _infoRow(
                            label: 'Rama seleccionada:',
                            value: check.branchName,
                            isDark: isDark,
                            monospace: true,
                          ),
                          const SizedBox(height: 6),
                          _infoRow(
                            label: 'Pertenece al ticket:',
                            value:
                                '#${check.detectedBranchTicketToken ?? 'desconocido'}',
                            isDark: isDark,
                            highlightColor: isDark
                                ? Colors.amber.shade200
                                : Colors.amber.shade900,
                          ),
                          const SizedBox(height: 6),
                          _infoRow(
                            label: 'Ticket actual:',
                            value: '#$ticketNumeroSolicitud',
                            isDark: isDark,
                          ),
                          const SizedBox(height: 6),
                          _infoRow(
                            label: 'Rama sugerida:',
                            value: check.suggestedBranchName,
                            isDark: isDark,
                            monospace: true,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '¿Deseas crear una nueva rama hotfix para el ticket #$ticketNumeroSolicitud '
                      'o continuar haciendo push en la rama seleccionada?',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onSurfaceVariant,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      key: const ValueKey('push_wrong_branch_cancel_btn'),
                      onPressed: () => onClose(_WrongBranchAction.cancel),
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
                      child: const Text(
                        'Cancelar',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('push_wrong_branch_continue_btn'),
                      onPressed: () => onClose(_WrongBranchAction.pushSelected),
                      icon: const Icon(Icons.cloud_upload_outlined, size: 15),
                      label: const Text(
                        'Hacer push en esta rama',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                        foregroundColor: isDark
                            ? Colors.amber.shade200
                            : Colors.amber.shade900,
                        side: BorderSide(
                          color: isDark
                              ? Colors.amber.shade600.withValues(alpha: 0.75)
                              : Colors.amber.shade700.withValues(alpha: 0.75),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                    FilledButton.icon(
                      key: const ValueKey('push_wrong_branch_create_btn'),
                      onPressed: () =>
                          onClose(_WrongBranchAction.createNewBranch),
                      icon: const Icon(Icons.add_rounded, size: 16),
                      label: const Text(
                        'Crear nueva rama',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.amber.shade800,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                        elevation: 0,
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
        ),
      ),
    );
  }

  Widget _infoRow({
    required String label,
    required String value,
    required bool isDark,
    bool monospace = false,
    Color? highlightColor,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 132,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: isDark ? Colors.white70 : Colors.black54,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: 11.5,
              fontFamily: monospace ? 'Consolas, monospace' : null,
              fontWeight: FontWeight.w700,
              color: highlightColor ?? (isDark ? Colors.white : Colors.black87),
            ),
          ),
        ),
      ],
    );
  }
}

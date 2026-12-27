import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/deploy_ticket.dart';
import '../../providers/procedimientos_provider.dart';
import '../../services/app_log.dart';
import '../../services/deploy_ticket_service.dart';
import '../../services/git_repository_config_service.dart';
import '../../services/git_service.dart';
import '../app_toast.dart';
import '../constellation_background.dart';
import '../floating_window.dart' show showFloatingDialog;
import '../git_repository_config_dialog.dart';
import 'git_auth_recovery_dialog.dart';
import 'git_terminal_console.dart';
import 'push_hotfix_dialog.dart';

/// Diálogo interactivo para crear una rama Hotfix y enlazarla con el ticket y el repositorio.
class CreateHotfixBranchDialog extends StatefulWidget {
  final DeployTicket ticket;
  final void Function([DeployTicket? result])? onClose;
  final bool initiallyCompleted;

  /// Si es `false`, al finalizar la creación muestra un botón para volver al
  /// invocador (ej. `PushHotfixDialog`) sin anidar un nuevo diálogo de push.
  final bool allowPushStep;

  const CreateHotfixBranchDialog({
    super.key,
    required this.ticket,
    this.onClose,
    this.initiallyCompleted = false,
    this.allowPushStep = true,
  });

  /// Muestra el diálogo usando `showFloatingDialog` para que quede en el overlay superior.
  static Future<DeployTicket?> show(
    BuildContext context, {
    required DeployTicket ticket,
    bool allowPushStep = true,
  }) {
    return showFloatingDialog<DeployTicket>(
      context,
      (ctx, close) => CreateHotfixBranchDialog(
        ticket: ticket,
        onClose: close,
        allowPushStep: allowPushStep,
      ),
      barrierDismissible: false,
    );
  }

  @override
  State<CreateHotfixBranchDialog> createState() =>
      _CreateHotfixBranchDialogState();
}

class _CreateHotfixBranchDialogState extends State<CreateHotfixBranchDialog> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _branchCtrl;
  late TextEditingController _repoCtrl;
  late TextEditingController _localCtrl;

  bool _loading = true;
  bool _submitting = false;
  bool _completed = false;
  bool _showingPushStep = false;
  DeployTicket? _completedTicket;
  String? _statusMessage;
  String? _errorMessage;
  bool _isAuthError = false;
  bool _useTicketOverride = false;
  String _globalLocalPath = '';
  bool _cancelRequested = false;
  GitCancelToken? _activeGitCancelToken;

  final List<GitCommandLog> _commandLogs = [];

  @override
  void initState() {
    super.initState();
    final defaultBranch = GitService.formatHotfixBranchName(
      numeroSolicitud: widget.ticket.numeroSolicitud,
    );
    _branchCtrl = TextEditingController(text: defaultBranch);
    _repoCtrl = TextEditingController();
    _localCtrl = TextEditingController();

    if (widget.initiallyCompleted) {
      _completed = true;
      _completedTicket = widget.ticket;
      _statusMessage =
          '¡Rama hotfix $defaultBranch creada y enlazada correctamente!';
    }

    _loadConfig();
  }

  @override
  void dispose() {
    _cancelRequested = true;
    _activeGitCancelToken?.cancel();
    _activeGitCancelToken = null;
    _branchCtrl.dispose();
    _repoCtrl.dispose();
    _localCtrl.dispose();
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

  void _handleCancelOrClose([DeployTicket? result]) {
    if (_submitting) {
      _cancelRequested = true;
      _activeGitCancelToken?.cancel();
      _activeGitCancelToken = null;
      if (mounted) {
        setState(() {
          _submitting = false;
          _statusMessage = null;
        });
      }
    }
    _closeDialog(result);
  }

  void _closeDialog([DeployTicket? result]) {
    if (widget.onClose != null) {
      widget.onClose!(result);
    } else {
      Navigator.of(context).maybePop(result);
    }
  }

  Future<void> _loadConfig() async {
    final configService = GitRepositoryConfigService();
    final config = await configService.getConfig();
    final resolved = await configService.resolveEffectiveLocalRepo(
      widget.ticket,
    );
    if (!mounted) return;

    final repoUrl = widget.ticket.rutaRepositorio?.trim().isNotEmpty == true
        ? widget.ticket.rutaRepositorio!.trim()
        : config.rutaRepositorio;

    setState(() {
      _repoCtrl.text = repoUrl;
      _globalLocalPath = config.rutaDirectorioLocal;
      _useTicketOverride = resolved.isTicketOverride;
      _localCtrl.text = resolved.path;
      _loading = false;
    });
  }

  Future<void> _openGlobalGitConfig() async {
    await GitRepositoryConfigDialog.show(
      context,
      onConfigChanged: () {
        _loadConfig();
      },
    );
  }

  Future<void> _openAuthRecoveryAndRetry({
    String? errorDetail,
    bool retryAfterAuth = true,
  }) async {
    final remoteUrl = _repoCtrl.text.trim();
    final authenticated = await GitAuthRecoveryDialog.show(
      context,
      remoteUrl: remoteUrl,
      errorDetail: errorDetail,
    );
    if (!mounted) return;
    if (authenticated) {
      final updatedConfig = await GitRepositoryConfigService().getConfig();
      if (!mounted) return;
      if (_repoCtrl.text.trim().isEmpty &&
          updatedConfig.rutaRepositorio.trim().isNotEmpty) {
        setState(() {
          _repoCtrl.text = updatedConfig.rutaRepositorio.trim();
        });
      }
      if (retryAfterAuth) {
        await _submit(allowAutoAuthPrompt: false);
      }
    }
  }

  Future<void> _openRemoteRepository() async {
    final webUrl = GitService.buildWebRepositoryUrl(
      remoteUrl: _repoCtrl.text.trim(),
      branchName: _completed ? _branchCtrl.text.trim() : null,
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

  Future<void> _pickLocalDirectory() async {
    final initial = _localCtrl.text.isNotEmpty ? _localCtrl.text : null;
    final selected = await FilePicker.getDirectoryPath(
      dialogTitle:
          'Seleccionar carpeta local donde se encuentra el repositorio Git clonado (.git)',
      initialDirectory: initial,
    );
    if (selected != null && selected.trim().isNotEmpty) {
      setState(() {
        _localCtrl.text = selected.trim();
      });
    }
  }

  Future<void> _submit({bool allowAutoAuthPrompt = true}) async {
    if (!_formKey.currentState!.validate()) return;

    final branchName = _branchCtrl.text.trim();
    final repoUrl = _repoCtrl.text.trim();
    final localPath = _localCtrl.text.trim();

    if (!Directory(localPath).existsSync()) {
      AppToast.error('La carpeta local del repositorio Git no existe en disco');
      return;
    }

    // Validación preventiva de permisos de escritura en la carpeta del repositorio
    try {
      final testFile = File(
        '$localPath${Platform.pathSeparator}.git_write_test_${DateTime.now().millisecondsSinceEpoch}',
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
            'No hay permisos de escritura en la carpeta seleccionada:\n$localPath\n\nDetalle: $e';
      });
      return;
    }

    final cancelToken = _startGitCancelToken();
    setState(() {
      _submitting = true;
      _errorMessage = null;
      _isAuthError = false;
      _statusMessage = 'Verificando repositorio Git local...';
      _commandLogs.clear();
    });

    String? detectedAuthFailureDetail;

    try {
      final git = GitService(
        workingDirectory: localPath,
        cancelToken: cancelToken,
        onCommandLog: (log) {
          if (mounted) {
            setState(() {
              _commandLogs.add(log);
            });
          }
        },
      );
      final isRepo = await git.isGitRepository();
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
      if (!isRepo) {
        final exportFolder = widget.ticket.rutaDirectorioLocal?.trim() ?? '';
        final sameAsTicketFolder =
            exportFolder.isNotEmpty &&
            exportFolder.toLowerCase() == localPath.toLowerCase();
        throw Exception(
          sameAsTicketFolder
              ? 'La carpeta seleccionada coincide con el directorio de archivos del ticket y NO es un repositorio Git (.git).\nSelecciona la carpeta donde tienes clonado el repositorio Git.'
              : 'La carpeta local especificada no contiene un repositorio Git inicializado (.git).',
        );
      }

      final configService = GitRepositoryConfigService();
      final currentConfig = await configService.getConfig();
      final effectiveRemoteUrl = repoUrl.isNotEmpty
          ? repoUrl
          : currentConfig.rutaRepositorio;

      if (currentConfig.authType == GitAuthType.token &&
          currentConfig.personalAccessToken.trim().isEmpty) {
        detectedAuthFailureDetail =
            'El modo de autenticación actual es Token PAT, pero no hay ningún token configurado.';
        throw Exception(detectedAuthFailureDetail);
      }

      // Sincronizar URL remota si fue suministrada
      if (repoUrl.isNotEmpty) {
        setState(() => _statusMessage = 'Sincronizando remoto origin...');
        final syncRes = await git.syncRemoteOrigin(
          repoUrl,
          description: 'Sincronizando URL remota origin ($repoUrl)',
        );
        if (!syncRes.isSuccess) {
          throw Exception(
            'Error al sincronizar remoto origin ($repoUrl): ${syncRes.stderr}',
          );
        }
      }

      // Paso 1 crítico: Posicionarse en la rama base (master/main)
      final baseBranch = await git.resolveDefaultBaseBranch();
      setState(
        () => _statusMessage = 'Posicionando en rama base $baseBranch...',
      );
      final checkoutBase = await git.checkout(
        baseBranch,
        description: 'Cambiando a rama base $baseBranch para sincronización',
      );
      if (!checkoutBase.isSuccess) {
        throw Exception(
          'Error al cambiar a la rama base $baseBranch: ${checkoutBase.stderr}',
        );
      }

      // Paso 2 crítico: git pull de master/main con autorización configurada
      // REGLA ESTRICTA: Hasta que master no esté actualizado, no avanzar a crear o comprobar rama hotfix.
      setState(
        () => _statusMessage =
            'Actualizando $baseBranch desde el repositorio remoto (git pull)...',
      );
      final pullRes = await git.pull(
        branch: baseBranch,
        remoteUrl: effectiveRemoteUrl,
        authType: currentConfig.authType,
        username: currentConfig.gitUsername,
        token: currentConfig.personalAccessToken,
        description:
            'Realizando actualización a la rama $baseBranch desde repositorio remoto (git pull)',
      );
      if (!pullRes.isSuccess) {
        final pullDetail = pullRes.output.isNotEmpty
            ? pullRes.output
            : pullRes.stderr;
        if (GitService.isAuthenticationError(pullDetail)) {
          detectedAuthFailureDetail = pullDetail;
        }
        throw Exception(
          'No se pudo actualizar la rama base local ($baseBranch) desde el repositorio remoto.\n'
          'Detalle Git: $pullDetail\n\n'
          'La operación se canceló para no bifurcar desde una base desactualizada.',
        );
      }

      // Paso 3: Solo habiendo actualizado la base con éxito, comprobar / crear rama hotfix
      final exists = await git.branchExists(branchName);
      if (exists) {
        setState(
          () => _statusMessage = 'Cambiando a rama existente $branchName...',
        );
        final checkoutRes = await git.checkout(
          branchName,
          description: 'Cambiando a rama hotfix existente $branchName',
        );
        if (!checkoutRes.isSuccess) {
          throw Exception(
            'Error al cambiar a la rama existente $branchName: ${checkoutRes.stderr}',
          );
        }
      } else {
        // Crear y posicionarse en la nueva rama hotfix desde el master/main actualizado
        setState(
          () => _statusMessage =
              'Creando rama hotfix $branchName desde $baseBranch...',
        );
        final createRes = await git.createAndCheckoutBranch(
          branchName,
          startPoint: baseBranch,
          description:
              'Creando y posicionando en nueva rama hotfix $branchName desde $baseBranch',
        );
        if (!createRes.isSuccess) {
          throw Exception(
            'Error al crear rama $branchName: ${createRes.stderr}',
          );
        }
      }

      // Paso 4: Guardar ruta Git según preferencia (global vs override por ticket)
      if (_useTicketOverride && widget.ticket.id.trim().isNotEmpty) {
        await configService.saveTicketLocalRepoOverride(
          widget.ticket.id,
          localPath,
        );
        if (repoUrl.isNotEmpty && repoUrl != currentConfig.rutaRepositorio) {
          await configService.saveConfig(
            rutaRepositorio: repoUrl,
            rutaDirectorioLocal: currentConfig.rutaDirectorioLocal,
            authType: currentConfig.authType,
            gitUsername: currentConfig.gitUsername,
            personalAccessToken: currentConfig.personalAccessToken,
          );
        }
      } else {
        if (widget.ticket.id.trim().isNotEmpty) {
          await configService.clearTicketLocalRepoOverride(widget.ticket.id);
        }
        await configService.saveConfig(
          rutaRepositorio: effectiveRemoteUrl,
          rutaDirectorioLocal: localPath,
          authType: currentConfig.authType,
          gitUsername: currentConfig.gitUsername,
          personalAccessToken: currentConfig.personalAccessToken,
        );
        _globalLocalPath = localPath;
      }

      // Paso 5: Determinar usuario activo y persistir ticket en backend
      // IMPORTANTE: No sobreescribir widget.ticket.rutaDirectorioLocal (directorio raíz de archivos del ticket)
      final activeUser =
          (procedimientosProvider.cdUsuario.trim().isNotEmpty
                  ? procedimientosProvider.cdUsuario.trim()
                  : DeployTicketService.currentUser)
              .toUpperCase();

      setState(
        () => _statusMessage = 'Enlazando hotfix al ticket en el servidor...',
      );
      final updatedTicket = widget.ticket.copyWith(
        rutaRepositorio: repoUrl,
        usuarioActualiza: activeUser,
      );

      final persistedTicket = await DeployTicketService.instance.save(
        updatedTicket,
      );

      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
      AppToast.success('Rama hotfix $branchName enlazada y activada con éxito');
      setState(() {
        _submitting = false;
        _completed = true;
        _completedTicket = persistedTicket;
        _statusMessage =
            '¡Rama hotfix $branchName creada y enlazada correctamente!';
      });
    } catch (e) {
      AppLog.instance.error(
        'Error al crear hotfix: $e',
        source: 'HotfixDialog',
      );
      if (!mounted || _cancelRequested || cancelToken.isCancelled) return;
      final cleanError = e.toString().replaceFirst('Exception: ', '');
      final isAuth =
          detectedAuthFailureDetail != null ||
          GitService.isAuthenticationError(cleanError);
      setState(() {
        _submitting = false;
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
      if (mounted && _submitting) {
        setState(() {
          _submitting = false;
          _statusMessage = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_showingPushStep) {
      return PushHotfixDialog(
        ticket: _completedTicket ?? widget.ticket,
        onClose: ([result]) => _closeDialog(result ?? _completedTicket),
      );
    }

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final bg = isDark ? const Color(0xFF1E1F25) : Colors.white;
    final headerBg = isDark ? const Color(0xFF26262B) : const Color(0xFFF6F8FA);
    final borderColor = isDark ? const Color(0xFF33353F) : Colors.grey.shade300;
    final inputBg = isDark ? const Color(0xFF1B1C22) : Colors.white;
    final cardBg = isDark ? const Color(0xFF252731) : const Color(0xFFF8FAFC);

    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 590,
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
              // Encabezado ConstellationHeader con gradiente ámbar/dorado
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
                      const Color(0xFFD97706), // Amber-600
                      Color.lerp(
                            const Color(0xFFB45309), // Amber-700
                            isDark ? Colors.black : const Color(0xFF78350F),
                            0.35,
                          ) ??
                          const Color(0xFFB45309),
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
                        Icons.alt_route_rounded,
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
                            'Crear / Enlazar Rama Hotfix',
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
                            'Ticket #${widget.ticket.numeroSolicitud} — Sincroniza local con remoto y crea hotfix',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Colors.white.withValues(alpha: 0.9),
                            ),
                          ),
                        ],
                      ),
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
                      onPressed: _submitting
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
                      onPressed: _submitting ? null : _openGlobalGitConfig,
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
                      color: Colors.white70,
                      hoverColor: Colors.white24,
                      tooltip: _submitting
                          ? 'Cancelar operación y cerrar'
                          : 'Cerrar',
                      onPressed: () => _handleCancelOrClose(_completedTicket),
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
                                  'Cargando ramas y contexto del ticket...',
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
                      : Form(
                          key: _formKey,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Tarjeta informativa del flujo
                              if (_completed)
                                Container(
                                  margin: const EdgeInsets.only(bottom: 16),
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: Colors.green.withValues(alpha: 0.12),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: Colors.green.shade600.withValues(
                                        alpha: 0.4,
                                      ),
                                    ),
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Icon(
                                        Icons.check_circle_rounded,
                                        size: 20,
                                        color: Colors.green,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            const Text(
                                              '¡Rama Hotfix Creada y Enlazada Exitosamente!',
                                              style: TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12.5,
                                                color: Colors.green,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              'La base master/main fue sincronizada y la rama hotfix está activa en tu repositorio local. Puedes presionar "Listo" para cerrar o "Publicar / Push Scripts" para generar los scripts y subir los cambios ahora.',
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                color: isDark
                                                    ? Colors.white70
                                                    : Colors.black87,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: cardBg,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: borderColor),
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Icon(
                                        Icons.info_outline_rounded,
                                        size: 18,
                                        color: Colors.amber.shade700,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          'Se actualizará la rama base local (master/main) desde el remoto mediante pull y se creará la rama aislada para este ticket sin afectar master.',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            height: 1.35,
                                            color: isDark
                                                ? Colors.white70
                                                : Colors.black87,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              const SizedBox(height: 16),
                              // Campo: Rama Hotfix
                              Text(
                                'Nombre de la Rama Hotfix',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Rama de trabajo aislada (la rama hotfix ya se asume actualizada)',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: isDark
                                      ? Colors.white54
                                      : Colors.black54,
                                ),
                              ),
                              const SizedBox(height: 6),
                              TextFormField(
                                controller: _branchCtrl,
                                enabled: !_submitting,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  fontFamily: 'Consolas, monospace',
                                ),
                                decoration: InputDecoration(
                                  filled: true,
                                  fillColor: inputBg,
                                  prefixIcon: const Icon(
                                    Icons.alt_route_rounded,
                                    size: 20,
                                  ),
                                  hintText: 'hf_12345_261027',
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
                                    vertical: 11,
                                  ),
                                ),
                                validator: (value) {
                                  if (value == null || value.trim().isEmpty) {
                                    return 'El nombre de la rama es obligatorio';
                                  }
                                  if (value.contains(' ')) {
                                    return 'El nombre de la rama no puede contener espacios';
                                  }
                                  return null;
                                },
                              ),

                              const SizedBox(height: 14),

                              // Campo: Ruta del Repositorio Git Local (separada del directorio de archivos del ticket)
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Ruta del Repositorio Git Local (Clon con .git)',
                                          style: theme.textTheme.labelMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          _useTicketOverride
                                              ? 'Usando ruta Git específica para este ticket (no afecta la carpeta de archivos del ticket)'
                                              : 'Usando ruta Git global (independiente de la carpeta raíz de archivos del ticket)',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: isDark
                                                ? Colors.white54
                                                : Colors.black54,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  TextButton.icon(
                                    onPressed: _submitting
                                        ? null
                                        : _openGlobalGitConfig,
                                    icon: const Icon(
                                      Icons.settings_outlined,
                                      size: 14,
                                    ),
                                    label: const Text(
                                      'Config. Git',
                                      style: TextStyle(fontSize: 11.5),
                                    ),
                                    style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 4,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              if (widget.ticket.id.trim().isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      ChoiceChip(
                                        label: const Text(
                                          'Ruta Git Global',
                                          style: TextStyle(fontSize: 11),
                                        ),
                                        selected: !_useTicketOverride,
                                        visualDensity: VisualDensity.compact,
                                        onSelected: _submitting
                                            ? null
                                            : (sel) {
                                                if (!sel) return;
                                                setState(() {
                                                  _useTicketOverride = false;
                                                  if (_globalLocalPath
                                                      .trim()
                                                      .isNotEmpty) {
                                                    _localCtrl.text =
                                                        _globalLocalPath;
                                                  }
                                                });
                                              },
                                      ),
                                      ChoiceChip(
                                        label: const Text(
                                          'Ruta exclusiva para este ticket',
                                          style: TextStyle(fontSize: 11),
                                        ),
                                        selected: _useTicketOverride,
                                        visualDensity: VisualDensity.compact,
                                        onSelected: _submitting
                                            ? null
                                            : (sel) {
                                                if (!sel) return;
                                                setState(() {
                                                  _useTicketOverride = true;
                                                });
                                              },
                                      ),
                                    ],
                                  ),
                                ),
                              TextFormField(
                                controller: _localCtrl,
                                enabled: !_submitting,
                                style: const TextStyle(fontSize: 12.5),
                                onChanged: (_) => setState(() {}),
                                decoration: InputDecoration(
                                  filled: true,
                                  fillColor: inputBg,
                                  hintText: 'C:\\Proyectos\\ClonRepositorioGit',
                                  prefixIcon: const Icon(
                                    Icons.folder_open_rounded,
                                    size: 20,
                                  ),
                                  suffixIcon: IconButton(
                                    icon: const Icon(
                                      Icons.drive_folder_upload_rounded,
                                    ),
                                    tooltip:
                                        'Seleccionar carpeta del clon Git...',
                                    onPressed: _submitting
                                        ? null
                                        : _pickLocalDirectory,
                                  ),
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
                                    vertical: 11,
                                  ),
                                ),
                                validator: (value) {
                                  if (value == null || value.trim().isEmpty) {
                                    return 'La ruta del repositorio Git local es requerida';
                                  }
                                  return null;
                                },
                              ),
                              Builder(
                                builder: (context) {
                                  final typedPath = _localCtrl.text.trim();
                                  if (typedPath.isEmpty) {
                                    return const SizedBox.shrink();
                                  }
                                  final exists = Directory(
                                    typedPath,
                                  ).existsSync();
                                  final hasGit =
                                      exists &&
                                      GitService.hasDotGitSync(typedPath);
                                  final ticketFilesDir =
                                      widget.ticket.rutaDirectorioLocal
                                          ?.trim() ??
                                      '';
                                  final matchesTicketExportDir =
                                      ticketFilesDir.isNotEmpty &&
                                      ticketFilesDir.toLowerCase() ==
                                          typedPath.toLowerCase();
                                  final color = hasGit
                                      ? Colors.green.shade600
                                      : Colors.amber.shade700;
                                  final msg = !exists
                                      ? 'La carpeta indicada aún no existe en disco.'
                                      : hasGit
                                      ? 'Repositorio Git detectado correctamente (.git).'
                                      : matchesTicketExportDir
                                      ? 'Atención: Esta ruta es la carpeta de archivos del ticket y no contiene .git. Elige la carpeta del clon Git.'
                                      : 'Esta carpeta no contiene un repositorio Git (.git).';
                                  return Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: Row(
                                      children: [
                                        Icon(
                                          hasGit
                                              ? Icons.check_circle_rounded
                                              : Icons.warning_amber_rounded,
                                          size: 14,
                                          color: color,
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            msg,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: color,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),

                              const SizedBox(height: 14),

                              // Campo: URL Remota (rutaRepositorio)
                              Text(
                                'Enlace Remoto al Servidor (rutaRepositorio)',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'URL del servidor Git para el push (Azure DevOps, GitHub, GitLab)',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: isDark
                                      ? Colors.white54
                                      : Colors.black54,
                                ),
                              ),
                              const SizedBox(height: 6),
                              TextFormField(
                                controller: _repoCtrl,
                                enabled: !_submitting,
                                style: const TextStyle(fontSize: 12.5),
                                decoration: InputDecoration(
                                  filled: true,
                                  fillColor: inputBg,
                                  prefixIcon: const Icon(
                                    Icons.cloud_outlined,
                                    size: 20,
                                  ),
                                  hintText:
                                      'https://dev.azure.com/... o git@...',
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
                                    vertical: 11,
                                  ),
                                ),
                                validator: (value) {
                                  if (value == null || value.trim().isEmpty) {
                                    return 'El enlace remoto es requerido';
                                  }
                                  return null;
                                },
                              ),

                              if (_statusMessage != null) ...[
                                const SizedBox(height: 14),
                                Row(
                                  children: [
                                    if (_submitting) ...[
                                      const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                    ] else if (_completed) ...[
                                      const Icon(
                                        Icons.check_circle_rounded,
                                        size: 16,
                                        color: Colors.green,
                                      ),
                                      const SizedBox(width: 8),
                                    ],
                                    Expanded(
                                      child: Text(
                                        _statusMessage!,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: _completed
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                          color: _completed
                                              ? Colors.green
                                              : null,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],

                              if (_errorMessage != null) ...[
                                const SizedBox(height: 14),
                                Container(
                                  padding: const EdgeInsets.all(10),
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
                                            onPressed: _submitting
                                                ? null
                                                : () =>
                                                      _openAuthRecoveryAndRetry(
                                                        errorDetail:
                                                            _errorMessage,
                                                        retryAfterAuth: true,
                                                      ),
                                            icon: const Icon(
                                              Icons.login_rounded,
                                              size: 16,
                                            ),
                                            label: const Text(
                                              'Autenticar ahora y reintentar',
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

                              // Mini-terminal de comandos Git enviados
                              if (_commandLogs.isNotEmpty || _submitting) ...[
                                const SizedBox(height: 16),
                                GitTerminalConsole(
                                  logs: _commandLogs,
                                  onClear: _submitting
                                      ? null
                                      : () => setState(
                                          () => _commandLogs.clear(),
                                        ),
                                ),
                              ],
                            ],
                          ),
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
                    if (!_completed) ...[
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        onPressed: () => _handleCancelOrClose(null),
                        child: Text(
                          _submitting ? 'Cancelar operación' : 'Cancelar',
                        ),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.amber.shade800,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        onPressed: _submitting ? null : () => _submit(),
                        icon: _submitting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.bolt_rounded, size: 18),
                        label: const Text('Crear / Activar Rama'),
                      ),
                    ] else ...[
                      if (widget.allowPushStep) ...[
                        OutlinedButton.icon(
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
                          onPressed: () => _closeDialog(_completedTicket),
                          icon: const Icon(
                            Icons.check_circle_rounded,
                            size: 18,
                          ),
                          label: const Text('Listo'),
                        ),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.green.shade700,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          onPressed: () =>
                              setState(() => _showingPushStep = true),
                          icon: const Icon(
                            Icons.cloud_upload_rounded,
                            size: 18,
                          ),
                          label: const Text('Publicar / Push Scripts'),
                        ),
                      ] else
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.teal.shade700,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          onPressed: () => _closeDialog(_completedTicket),
                          icon: const Icon(
                            Icons.check_circle_rounded,
                            size: 18,
                          ),
                          label: const Text('Usar esta rama y volver al Push'),
                        ),
                    ],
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

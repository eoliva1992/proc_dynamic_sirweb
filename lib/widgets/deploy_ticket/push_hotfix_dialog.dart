import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/deploy_ticket.dart';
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

  const PushHotfixDialog({super.key, required this.ticket, this.onClose});

  /// Muestra el modal usando `showFloatingDialog` para asegurar que quede por encima
  /// de la ventana flotante de tickets.
  static Future<DeployTicket?> show(
    BuildContext context, {
    required DeployTicket ticket,
  }) {
    return showFloatingDialog<DeployTicket>(
      context,
      (ctx, close) => PushHotfixDialog(ticket: ticket, onClose: close),
    );
  }

  @override
  State<PushHotfixDialog> createState() => _PushHotfixDialogState();
}

class _PushHotfixDialogState extends State<PushHotfixDialog> {
  late TextEditingController _commitMsgCtrl;
  String _currentBranch = '';
  String _remoteUrl = '';
  String _localPath = '';
  bool _isTicketOverride = false;
  GitAuthType _authType = GitAuthType.token;
  String _username = '';
  String _token = '';

  bool _loading = true;
  bool _executing = false;
  String _stepStatus = '';
  String? _errorMessage;
  bool _isAuthError = false;

  final List<GitCommandLog> _commandLogs = [];
  List<ExportedDeployFile> _exportedFiles = [];
  late final List<_ArtifactItem> _allArtifacts;
  final Set<String> _selectedArtifactKeys = {};

  @override
  void initState() {
    super.initState();
    final defaultCommit =
        'hotfix: pase #${widget.ticket.numeroSolicitud} (${widget.ticket.tipoSolicitud})';
    _commitMsgCtrl = TextEditingController(text: defaultCommit);
    _allArtifacts = _collectArtifacts();
    _selectedArtifactKeys.addAll(_allArtifacts.map((a) => a.selectionKey));
    _initContext();
  }

  @override
  void dispose() {
    _commitMsgCtrl.dispose();
    super.dispose();
  }

  void _closeDialog([DeployTicket? result]) {
    if (widget.onClose != null) {
      widget.onClose!(result);
    } else {
      Navigator.of(context).maybePop(result);
    }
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

    String branch = '';
    if (local.isNotEmpty && Directory(local).existsSync()) {
      final git = GitService(workingDirectory: local);
      branch = (await git.getCurrentBranch()) ?? '';
    }

    if (branch.isEmpty) {
      branch = GitService.formatHotfixBranchName(
        numeroSolicitud: widget.ticket.numeroSolicitud,
      );
    }

    if (!mounted) return;
    setState(() {
      _remoteUrl = remote;
      _localPath = local;
      _isTicketOverride = resolved.isTicketOverride;
      _currentBranch = branch;
      _authType = config.authType;
      _username = config.gitUsername;
      _token = config.personalAccessToken;
      _loading = false;
    });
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

    return widget.ticket.copyWith(
      reglasNegocio: filterStrings(widget.ticket.reglasNegocio, 'RN'),
      procedimientos: filterStrings(widget.ticket.procedimientos, 'PROC'),
      paquetes: filterStrings(widget.ticket.paquetes, 'PCK'),
      funciones: filterStrings(widget.ticket.funciones, 'FUN'),
      sql: filterScripts(widget.ticket.sql, 'SQL'),
      reverseSql: filterScripts(widget.ticket.reverseSql, 'RSQL'),
      objetos: filterStrings(widget.ticket.objetos, 'OBJ'),
      triggers: filterStrings(widget.ticket.triggers, 'TRG'),
      bloqueLogico: filterScripts(widget.ticket.bloqueLogico, 'BLK'),
    );
  }

  Future<void> _executeGenerateAndPush({
    bool allowAutoAuthPrompt = true,
  }) async {
    if (_selectedArtifactKeys.isEmpty) {
      AppToast.warning('Selecciona al menos un archivo para hacer push');
      return;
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

    setState(() {
      _executing = true;
      _errorMessage = null;
      _isAuthError = false;
      _stepStatus = 'Extrayendo y generando scripts SQL de hotfix...';
      _commandLogs.clear();
    });

    String? detectedAuthFailureDetail;

    try {
      if (_authType == GitAuthType.token && _token.trim().isEmpty) {
        detectedAuthFailureDetail =
            'El modo de autenticación actual es Token PAT, pero no hay ningún token configurado.';
        throw Exception(detectedAuthFailureDetail);
      }

      // 1. Generar scripts directamente en el clon Git local (sin .xlsx ni paseambientescript)
      final exporter = DeployTicketExporterService.instance;
      final filteredTicket = _buildFilteredTicket();
      final exported = await exporter.exportarScriptsHotfix(
        ticket: filteredTicket,
        targetDirectoryPath: _localPath,
        onProgress: (p) {
          if (mounted) {
            setState(() {
              _stepStatus = p.mensaje;
            });
          }
        },
      );

      if (exported.isEmpty) {
        throw Exception(
          'No se encontraron scripts SQL para exportar en este ticket. Operación cancelada.',
        );
      }

      if (mounted) {
        setState(() {
          _exportedFiles = exported;
        });
      }

      // 2. Comprobar que estemos en la rama adecuada o cambiar a ella
      final git = GitService(
        workingDirectory: _localPath,
        onCommandLog: (log) {
          if (mounted) {
            setState(() {
              _commandLogs.add(log);
            });
          }
        },
      );
      final activeBranch = await git.getCurrentBranch();

      if (activeBranch != _currentBranch) {
        setState(() => _stepStatus = 'Cambiando a rama $_currentBranch...');
        final branchExists = await git.branchExists(_currentBranch);
        if (branchExists) {
          final checkoutRes = await git.checkout(
            _currentBranch,
            description: 'Posicionando en rama de trabajo $_currentBranch',
          );
          if (!checkoutRes.isSuccess) {
            throw Exception(
              'Error al cambiar a rama $_currentBranch: ${checkoutRes.stderr}',
            );
          }
        } else {
          final checkoutRes = await git.createAndCheckoutBranch(
            _currentBranch,
            description: 'Creando y posicionando en rama $_currentBranch',
          );
          if (!checkoutRes.isSuccess) {
            throw Exception(
              'Error al crear rama $_currentBranch: ${checkoutRes.stderr}',
            );
          }
        }
      }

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
        if (!addRes.isSuccess) {
          final addAllRes = await git.add(
            '.',
            description: 'Añadiendo todos los cambios detectados (git add .)',
          );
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
      );

      final persistedTicket = await DeployTicketService.instance.save(
        updatedTicket,
      );

      if (!mounted) return;
      AppToast.success(
        'Push realizado con éxito en rama $_currentBranch (${exported.length} scripts)',
      );
      _closeDialog(persistedTicket);
    } catch (e) {
      AppLog.instance.error('Error en Push Hotfix: $e', source: 'PushHotfix');
      if (!mounted) return;
      final cleanError = e.toString().replaceFirst('Exception: ', '');
      final isAuth =
          detectedAuthFailureDetail != null ||
          GitService.isAuthenticationError(cleanError);
      setState(() {
        _executing = false;
        _errorMessage = cleanError;
        _isAuthError = isAuth;
      });

      if (isAuth && allowAutoAuthPrompt) {
        await _openAuthRecoveryAndRetry(
          errorDetail: detectedAuthFailureDetail ?? cleanError,
          retryAfterAuth: true,
        );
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
                            'Rama: $_currentBranch | Ticket #${widget.ticket.numeroSolicitud}',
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
                      onPressed: _executing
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
                      onPressed: _executing ? null : _openGlobalGitConfig,
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 20),
                      color: Colors.white70,
                      hoverColor: Colors.white24,
                      tooltip: 'Cerrar',
                      onPressed: _executing ? null : () => _closeDialog(null),
                    ),
                  ],
                ),
              ),

              // Contenido
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: _loading
                      ? const SizedBox(
                          height: 160,
                          child: Center(child: CircularProgressIndicator()),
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
                                        onPressed: _executing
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
                                      else
                                        Container(
                                          constraints: const BoxConstraints(
                                            maxHeight: 180,
                                          ),
                                          child: ListView.separated(
                                            shrinkWrap: true,
                                            itemCount: filteredArtifacts.length,
                                            separatorBuilder: (_, _) => Divider(
                                              height: 1,
                                              color: borderColor.withValues(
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
                                              return InkWell(
                                                onTap: _executing
                                                    ? null
                                                    : () =>
                                                          _toggleArtifactSelection(
                                                            art,
                                                            !isSelected,
                                                          ),
                                                borderRadius:
                                                    BorderRadius.circular(6),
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
                                                          value: isSelected,
                                                          visualDensity:
                                                              VisualDensity
                                                                  .compact,
                                                          materialTapTargetSize:
                                                              MaterialTapTargetSize
                                                                  .shrinkWrap,
                                                          onChanged: _executing
                                                              ? null
                                                              : (val) =>
                                                                    _toggleArtifactSelection(
                                                                      art,
                                                                      val,
                                                                    ),
                                                        ),
                                                      ),
                                                      const SizedBox(width: 4),
                                                      Container(
                                                        padding:
                                                            const EdgeInsets.symmetric(
                                                              horizontal: 5,
                                                              vertical: 1.5,
                                                            ),
                                                        decoration: BoxDecoration(
                                                          color: isDark
                                                              ? Colors.white10
                                                              : Colors
                                                                    .grey
                                                                    .shade200,
                                                          borderRadius:
                                                              BorderRadius.circular(
                                                                4,
                                                              ),
                                                        ),
                                                        child: Text(
                                                          '#${art.nuOrden}',
                                                          style: TextStyle(
                                                            fontSize: 10,
                                                            fontWeight:
                                                                FontWeight.w700,
                                                            color: isDark
                                                                ? Colors.white70
                                                                : Colors
                                                                      .black87,
                                                          ),
                                                        ),
                                                      ),
                                                      const SizedBox(width: 6),
                                                      _badge(
                                                        art.categoria,
                                                        art.color,
                                                      ),
                                                      const SizedBox(width: 8),
                                                      Expanded(
                                                        child: Text(
                                                          art.nombre,
                                                          style: TextStyle(
                                                            fontSize: 11.5,
                                                            fontWeight:
                                                                FontWeight.w600,
                                                            fontFamily:
                                                                'Consolas, monospace',
                                                            color: isSelected
                                                                ? null
                                                                : (isDark
                                                                      ? Colors
                                                                            .white38
                                                                      : Colors
                                                                            .black38),
                                                            decoration:
                                                                isSelected
                                                                ? null
                                                                : TextDecoration
                                                                      .lineThrough,
                                                          ),
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 6),
                                                      IconButton(
                                                        icon: const Icon(
                                                          Icons
                                                              .open_in_new_rounded,
                                                          size: 15,
                                                        ),
                                                        tooltip:
                                                            'Abrir en editor de SQL',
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
                                        ),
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

                            if (_stepStatus.isNotEmpty) ...[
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
                                                Colors.amber.shade700,
                                            foregroundColor: Colors.black,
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
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: _executing ? null : () => _closeDialog(null),
                      child: const Text('Cancelar'),
                    ),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.greenAccent.shade700,
                        foregroundColor: Colors.black,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: (_executing || _selectedArtifactKeys.isEmpty)
                          ? null
                          : () => _executeGenerateAndPush(),
                      icon: _executing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.black,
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
    final effectiveLang =
        (scriptName?.toLowerCase().endsWith('.yaml') == true ||
            scriptName?.toLowerCase().endsWith('.yml') == true ||
            filePath?.toLowerCase().endsWith('.yaml') == true ||
            filePath?.toLowerCase().endsWith('.yml') == true)
        ? 'yaml'
        : language;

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
    final rawLower = item.nombre.trim().toLowerCase();
    final normalizedBase = DeployTicketOrderItem.normalizeNameForIdentity(
      item.categoria,
      item.nombre,
    ).replaceAll(RegExp(r'\s+'), '_');
    final searchToken = item.categoria == 'RSQL'
        ? '${normalizedBase}reverse'
        : normalizedBase;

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

    // Si tiene contenido directo (SQL, BLK, RSQL)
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
        bucketsByKey
            .putIfAbsent(idKey, () => [])
            .add(
              _ArtifactItem(
                name,
                category,
                color,
                categoryIndex: idx,
                contenidoDirecto: item.contenido,
              ),
            );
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
      final bucket = bucketsByKey[orderItem.identityKey];
      if (bucket != null && bucket.isNotEmpty) {
        final matched = bucket.removeAt(0);
        ordered.add(matched.copyWithOrder(ordered.length + 1));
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

  const _ArtifactItem(
    this.nombre,
    this.categoria,
    this.color, {
    this.categoryIndex = 0,
    this.nuOrden = 1,
    this.contenidoDirecto,
  });

  _ArtifactItem copyWithOrder(int nextOrder) => _ArtifactItem(
    nombre,
    categoria,
    color,
    categoryIndex: categoryIndex,
    nuOrden: nextOrder,
    contenidoDirecto: contenidoDirecto,
  );

  String get selectionKey => '$categoria::$categoryIndex::$nombre';
}

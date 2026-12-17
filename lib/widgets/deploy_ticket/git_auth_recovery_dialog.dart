import 'package:flutter/material.dart';

import '../../services/git_repository_config_service.dart';
import '../../services/git_service.dart';
import '../app_toast.dart';
import '../constellation_background.dart';
import '../floating_window.dart' show showFloatingDialog;

/// Diálogo interactivo de recuperación de autenticación Git.
///
/// Se abre cuando falla una operación remota (`git pull` / `git push`) por credenciales
/// o cuando el usuario decide autenticarse bajo demanda desde los diálogos de Hotfix.
/// Soporta:
///  - Token PAT (con usuario opcional)
///  - Login interactivo del sistema (Git Credential Manager / Navegador OAuth)
///  - SSH (Clave privada local)
class GitAuthRecoveryDialog extends StatefulWidget {
  final String remoteUrl;
  final String? errorDetail;
  final void Function([bool? authenticated])? onClose;

  const GitAuthRecoveryDialog({
    super.key,
    required this.remoteUrl,
    this.errorDetail,
    this.onClose,
  });

  /// Muestra el diálogo y retorna `true` si las credenciales fueron actualizadas/autenticadas
  /// y el usuario desea reintentar la operación Git.
  static Future<bool> show(
    BuildContext context, {
    required String remoteUrl,
    String? errorDetail,
  }) async {
    final res = await showFloatingDialog<bool>(
      context,
      (ctx, close) => GitAuthRecoveryDialog(
        remoteUrl: remoteUrl,
        errorDetail: errorDetail,
        onClose: close,
      ),
    );
    return res == true;
  }

  @override
  State<GitAuthRecoveryDialog> createState() => _GitAuthRecoveryDialogState();
}

class _GitAuthRecoveryDialogState extends State<GitAuthRecoveryDialog> {
  late TextEditingController _remoteUrlCtrl;
  late TextEditingController _usernameCtrl;
  late TextEditingController _tokenCtrl;

  GitAuthType _authType = GitAuthType.token;
  bool _obscureToken = true;
  bool _loading = true;
  bool _verifying = false;
  bool _saving = false;
  GitRemoteValidationResult? _validationResult;

  @override
  void initState() {
    super.initState();
    _remoteUrlCtrl = TextEditingController(text: widget.remoteUrl);
    _usernameCtrl = TextEditingController();
    _tokenCtrl = TextEditingController();
    _loadCurrentAuth();
  }

  @override
  void dispose() {
    _remoteUrlCtrl.dispose();
    _usernameCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  void _close([bool result = false]) {
    if (widget.onClose != null) {
      widget.onClose!(result);
    } else {
      Navigator.of(context).maybePop(result);
    }
  }

  Future<void> _loadCurrentAuth() async {
    final config = await GitRepositoryConfigService().getConfig();
    if (!mounted) return;
    setState(() {
      if (_remoteUrlCtrl.text.trim().isEmpty &&
          config.rutaRepositorio.isNotEmpty) {
        _remoteUrlCtrl.text = config.rutaRepositorio;
      }
      _authType = config.authType;
      _usernameCtrl.text = config.gitUsername;
      _tokenCtrl.text = config.personalAccessToken;
      _loading = false;
    });
  }

  Future<void> _testOrAuthenticate() async {
    final remote = _remoteUrlCtrl.text.trim();
    if (remote.isEmpty) {
      AppToast.warning('Ingresa la URL del repositorio remoto');
      return;
    }

    if (_authType == GitAuthType.token && _tokenCtrl.text.trim().isEmpty) {
      AppToast.warning('Ingresa un Personal Access Token (PAT) válido');
      return;
    }

    setState(() {
      _verifying = true;
      _validationResult = null;
    });

    try {
      GitRemoteValidationResult res;
      if (_authType == GitAuthType.token) {
        res = await GitService.validateRemoteAccessToken(
          remoteUrl: remote,
          personalAccessToken: _tokenCtrl.text.trim(),
          username: _usernameCtrl.text.trim(),
        );
      } else if (_authType == GitAuthType.system) {
        res = await GitService.authenticateInteractiveWithSystem(
          remoteUrl: remote,
        );
      } else {
        res = await GitService.validateSshAccess(remoteUrl: remote);
      }

      if (!mounted) return;
      setState(() {
        _validationResult = res;
      });

      if (res.isValid) {
        AppToast.success('Autenticación verificada correctamente');
      } else {
        AppToast.error(res.message);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _validationResult = GitRemoteValidationResult(
          isValid: false,
          message: 'Error inesperado al autenticar: $e',
        );
      });
    } finally {
      if (mounted) {
        setState(() => _verifying = false);
      }
    }
  }

  Future<void> _saveAndRetry() async {
    final remote = _remoteUrlCtrl.text.trim();
    if (remote.isEmpty) {
      AppToast.warning('La URL remota del repositorio es obligatoria');
      return;
    }

    if (_authType == GitAuthType.token && _tokenCtrl.text.trim().isEmpty) {
      AppToast.warning(
        'Ingresa el Personal Access Token (PAT) o cambia al método Sistema / SSH',
      );
      return;
    }

    setState(() => _saving = true);
    try {
      // Si eligió Sistema (GCM) y aún no ha validado en esta sesión, disparar login interactivo primero
      if (_authType == GitAuthType.system &&
          (_validationResult == null || !_validationResult!.isValid)) {
        final res = await GitService.authenticateInteractiveWithSystem(
          remoteUrl: remote,
        );
        if (!mounted) return;
        setState(() => _validationResult = res);
        if (!res.isValid) {
          setState(() => _saving = false);
          AppToast.error('No se completó el inicio de sesión: ${res.message}');
          return;
        }
      }

      await GitRepositoryConfigService().saveAuthCredentials(
        authType: _authType,
        gitUsername: _usernameCtrl.text.trim(),
        personalAccessToken: _tokenCtrl.text.trim(),
        rutaRepositorio: remote,
      );

      if (!mounted) return;
      AppToast.success('Credenciales actualizadas. Reintentando operación...');
      _close(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppToast.error('No se pudieron guardar las credenciales: $e');
    }
  }

  Widget _buildAuthOptionTab({
    required GitAuthType type,
    required IconData icon,
    required String label,
    required ColorScheme cs,
    required bool isDark,
  }) {
    final selected = _authType == type;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: (_verifying || _saving)
            ? null
            : () => setState(() {
                  _authType = type;
                  _validationResult = null;
                }),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
          decoration: BoxDecoration(
            color: selected ? cs.primary : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 15,
                color: selected
                    ? Colors.white
                    : (isDark ? Colors.white70 : Colors.black87),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: selected
                        ? Colors.white
                        : (isDark ? Colors.white70 : Colors.black87),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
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
          width: 580,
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
                color: Colors.black.withValues(alpha: isDark ? 0.5 : 0.16),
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
                height: 62,
                onDark: true,
                lineColor: Colors.white.withValues(alpha: 0.25),
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(16),
                  topRight: Radius.circular(16),
                ),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      const Color(0xFFDC2626), // Red-600
                      Color.lerp(
                            const Color(0xFF991B1B),
                            isDark ? Colors.black : const Color(0xFF7F1D1D),
                            0.35,
                          ) ??
                          const Color(0xFF991B1B),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.35),
                          width: 1.5,
                        ),
                      ),
                      child: const Icon(
                        Icons.lock_person_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Text(
                            'Autenticación de Repositorio Git Requerida',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Actualiza tus credenciales o inicia sesión para continuar con el Hotfix',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Colors.white.withValues(alpha: 0.88),
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 19),
                      color: Colors.white70,
                      tooltip: 'Cerrar',
                      onPressed: (_verifying || _saving)
                          ? null
                          : () => _close(false),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: _loading
                      ? SizedBox(
                          height: 140,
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
                                  'Verificando credenciales Git...',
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
                            if (widget.errorDetail != null &&
                                widget.errorDetail!.trim().isNotEmpty) ...[
                              Container(
                                padding: const EdgeInsets.all(11),
                                decoration: BoxDecoration(
                                  color: Colors.red.shade900.withValues(
                                    alpha: isDark ? 0.22 : 0.08,
                                  ),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: Colors.red.shade600.withValues(
                                      alpha: 0.45,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(
                                      Icons.warning_amber_rounded,
                                      size: 17,
                                      color: isDark
                                          ? Colors.red.shade300
                                          : Colors.red.shade700,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        GitService.cleanRemoteErrorMessage(
                                          widget.errorDetail!,
                                        ),
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: isDark
                                              ? Colors.red.shade200
                                              : Colors.red.shade900,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 14),
                            ],

                            Text(
                              'Repositorio Remoto',
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 5),
                            TextFormField(
                              controller: _remoteUrlCtrl,
                              enabled: !_verifying && !_saving,
                              style: const TextStyle(
                                fontSize: 12,
                                fontFamily: 'Consolas, monospace',
                              ),
                              decoration: InputDecoration(
                                filled: true,
                                fillColor: inputBg,
                                prefixIcon: const Icon(
                                  Icons.cloud_outlined,
                                  size: 18,
                                ),
                                hintText:
                                    'https://dev.azure.com/org/project/_git/repo',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: BorderSide(color: borderColor),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  borderSide: BorderSide(color: borderColor),
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                              ),
                            ),

                            const SizedBox(height: 16),
                            Text(
                              'MÉTODO DE AUTENTICACIÓN',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.7,
                                color: cs.primary,
                              ),
                            ),
                            const SizedBox(height: 8),

                            Container(
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: cardBg,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: borderColor),
                              ),
                              child: Row(
                                children: [
                                  _buildAuthOptionTab(
                                    type: GitAuthType.token,
                                    icon: Icons.key_rounded,
                                    label: 'Token PAT',
                                    cs: cs,
                                    isDark: isDark,
                                  ),
                                  const SizedBox(width: 4),
                                  _buildAuthOptionTab(
                                    type: GitAuthType.system,
                                    icon: Icons.open_in_browser_rounded,
                                    label: 'Sistema / Navegador',
                                    cs: cs,
                                    isDark: isDark,
                                  ),
                                  const SizedBox(width: 4),
                                  _buildAuthOptionTab(
                                    type: GitAuthType.ssh,
                                    icon: Icons.terminal_rounded,
                                    label: 'SSH Local',
                                    cs: cs,
                                    isDark: isDark,
                                  ),
                                ],
                              ),
                            ),

                            const SizedBox(height: 14),

                            if (_authType == GitAuthType.token) ...[
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    flex: 2,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Usuario (Opcional)',
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        const SizedBox(height: 5),
                                        TextFormField(
                                          controller: _usernameCtrl,
                                          enabled: !_verifying && !_saving,
                                          style: const TextStyle(fontSize: 12),
                                          decoration: InputDecoration(
                                            filled: true,
                                            fillColor: inputBg,
                                            hintText: 'pat (por defecto)',
                                            prefixIcon: const Icon(
                                              Icons.person_outline_rounded,
                                              size: 17,
                                            ),
                                            border: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              borderSide: BorderSide(
                                                color: borderColor,
                                              ),
                                            ),
                                            enabledBorder: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              borderSide: BorderSide(
                                                color: borderColor,
                                              ),
                                            ),
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                                  horizontal: 10,
                                                  vertical: 10,
                                                ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    flex: 4,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Personal Access Token (PAT) *',
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        const SizedBox(height: 5),
                                        TextFormField(
                                          controller: _tokenCtrl,
                                          obscureText: _obscureToken,
                                          enabled: !_verifying && !_saving,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            fontFamily: 'Consolas, monospace',
                                          ),
                                          decoration: InputDecoration(
                                            filled: true,
                                            fillColor: inputBg,
                                            hintText:
                                                'Pegar token Azure DevOps / GitHub / GitLab',
                                            prefixIcon: const Icon(
                                              Icons.lock_outline_rounded,
                                              size: 17,
                                            ),
                                            suffixIcon: IconButton(
                                              icon: Icon(
                                                _obscureToken
                                                    ? Icons
                                                          .visibility_off_outlined
                                                    : Icons.visibility_outlined,
                                                size: 18,
                                              ),
                                              onPressed: () => setState(
                                                () => _obscureToken =
                                                    !_obscureToken,
                                              ),
                                            ),
                                            border: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              borderSide: BorderSide(
                                                color: borderColor,
                                              ),
                                            ),
                                            enabledBorder: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              borderSide: BorderSide(
                                                color: borderColor,
                                              ),
                                            ),
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                                  horizontal: 10,
                                                  vertical: 10,
                                                ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Align(
                                alignment: Alignment.centerRight,
                                child: OutlinedButton.icon(
                                  onPressed: (_verifying || _saving)
                                      ? null
                                      : _testOrAuthenticate,
                                  icon: _verifying
                                      ? const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.network_check_rounded,
                                          size: 16,
                                        ),
                                  label: Text(
                                    _verifying
                                        ? 'Verificando...'
                                        : 'Probar Token y Conexión',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                              ),
                            ] else if (_authType == GitAuthType.system) ...[
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: cardBg,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: borderColor),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Icon(
                                          Icons.open_in_browser_rounded,
                                          size: 19,
                                          color: cs.primary,
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            'Utiliza Git Credential Manager (GCM) de tu sistema operativo para iniciar sesión con Microsoft / Azure DevOps, GitHub o navegador web.',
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
                                    const SizedBox(height: 10),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: FilledButton.tonalIcon(
                                        onPressed: (_verifying || _saving)
                                            ? null
                                            : _testOrAuthenticate,
                                        icon: _verifying
                                            ? const SizedBox(
                                                width: 14,
                                                height: 14,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                    ),
                                              )
                                            : const Icon(
                                                Icons.login_rounded,
                                                size: 16,
                                              ),
                                        label: Text(
                                          _verifying
                                              ? 'Esperando inicio de sesión...'
                                              : 'Iniciar sesión con Git / Navegador',
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ] else ...[
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: cardBg,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: borderColor),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Icon(
                                          Icons.terminal_rounded,
                                          size: 18,
                                          color: Colors.blueAccent.shade200,
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            'Se empleará la clave SSH configurada en tu usuario (~/.ssh o ssh-agent). Asegúrate de usar una URL SSH (ej. git@ssh.dev.azure.com:...).',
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
                                    const SizedBox(height: 10),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: OutlinedButton.icon(
                                        onPressed: (_verifying || _saving)
                                            ? null
                                            : _testOrAuthenticate,
                                        icon: _verifying
                                            ? const SizedBox(
                                                width: 14,
                                                height: 14,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                    ),
                                              )
                                            : const Icon(
                                                Icons.network_check_rounded,
                                                size: 16,
                                              ),
                                        label: Text(
                                          _verifying
                                              ? 'Comprobando SSH...'
                                              : 'Comprobar acceso SSH',
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],

                            if (_validationResult != null) ...[
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 9,
                                ),
                                decoration: BoxDecoration(
                                  color: _validationResult!.isValid
                                      ? Colors.greenAccent.shade700.withValues(
                                          alpha: 0.12,
                                        )
                                      : Colors.redAccent.shade700.withValues(
                                          alpha: 0.12,
                                        ),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: _validationResult!.isValid
                                        ? Colors.greenAccent.shade700
                                              .withValues(alpha: 0.45)
                                        : Colors.redAccent.shade700.withValues(
                                            alpha: 0.45,
                                          ),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      _validationResult!.isValid
                                          ? Icons.check_circle_rounded
                                          : Icons.error_outline_rounded,
                                      size: 16,
                                      color: _validationResult!.isValid
                                          ? Colors.greenAccent.shade700
                                          : Colors.redAccent.shade400,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _validationResult!.message,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: _validationResult!.isValid
                                              ? (isDark
                                                    ? Colors.greenAccent.shade100
                                                    : Colors.green.shade800)
                                              : (isDark
                                                    ? Colors.redAccent.shade100
                                                    : Colors.red.shade800),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                ),
              ),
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
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: (_verifying || _saving)
                          ? null
                          : () => _close(false),
                      child: const Text('Cancelar'),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: cs.primary,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: (_verifying || _saving) ? null : _saveAndRetry,
                      icon: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Guardar y Reintentar'),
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
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/azure_devops_models.dart';
import '../../services/azure_devops_auth_service.dart';
import '../../services/azure_devops_service.dart';
import '../app_toast.dart';
import '../constellation_background.dart';
import '../floating_window.dart' show showFloatingDialog;

/// Modal para configurar y probar la credencial stateless de Azure DevOps
/// (`X-AzDo-Pat` o `X-AzDo-Bearer`) del usuario actual.
class AzureDevOpsAuthDialog extends StatefulWidget {
  final String? renewalReason;
  final void Function([bool? result])? onClose;

  const AzureDevOpsAuthDialog({super.key, this.renewalReason, this.onClose});

  static bool _isOpen = false;

  static Future<bool> show(
    BuildContext context, {
    String? renewalReason,
  }) async {
    if (_isOpen) return false;
    _isOpen = true;
    try {
      final result = await showFloatingDialog<bool>(
        context,
        (ctx, close) =>
            AzureDevOpsAuthDialog(renewalReason: renewalReason, onClose: close),
        barrierDismissible: true,
      );
      return result == true;
    } finally {
      _isOpen = false;
    }
  }

  @override
  State<AzureDevOpsAuthDialog> createState() => _AzureDevOpsAuthDialogState();
}

class _AzureDevOpsAuthDialogState extends State<AzureDevOpsAuthDialog> {
  final TextEditingController _tokenCtrl = TextEditingController();
  AzureDevOpsAuthMode _mode = AzureDevOpsAuthMode.pat;
  bool _obscureToken = true;
  bool _testing = false;
  bool _saving = false;
  AzureDevOpsAuthContext? _verifiedContext;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadExisting();
  }

  Future<void> _loadExisting() async {
    final existing = await AzureDevOpsAuthService.instance.loadCredentials();
    if (!mounted) return;
    setState(() {
      if (existing != null) {
        _mode = existing.mode;
        _tokenCtrl.text = existing.token;
      }
      _verifiedContext = AzureDevOpsAuthService.instance.authContext.value;
      if (widget.renewalReason != null &&
          widget.renewalReason!.trim().isNotEmpty) {
        _errorMessage = widget.renewalReason!.trim();
      } else if (AzureDevOpsAuthService.instance.needsRenewal.value) {
        _errorMessage = AzureDevOpsAuthService.instance.lastAuthError.value;
      }
    });
  }

  @override
  void dispose() {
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

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      AppToast.warning('El portapapeles está vacío.');
      return;
    }
    setState(() {
      _tokenCtrl.text = text;
      _errorMessage = null;
    });
  }

  Future<void> _testConnection() async {
    final token = _tokenCtrl.text.trim();
    if (token.isEmpty) {
      setState(() {
        _errorMessage = 'Ingresa un PAT o Token Bearer antes de probar.';
        _verifiedContext = null;
      });
      return;
    }

    setState(() {
      _testing = true;
      _errorMessage = null;
    });

    try {
      final ctx = await AzureDevOpsService.instance.getAuthStatus(
        overrideCredentials: AzureDevOpsCredentials(mode: _mode, token: token),
        updateSharedState: false,
      );
      if (!mounted) return;
      setState(() {
        _verifiedContext = ctx;
        _errorMessage = null;
      });
      AppToast.success('Conexión verificada: ${ctx.displayLabel}');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _verifiedContext = null;
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  Future<void> _saveAndVerify() async {
    final token = _tokenCtrl.text.trim();
    if (token.isEmpty) {
      setState(() {
        _errorMessage = 'Ingresa tu credencial de Azure DevOps para guardar.';
      });
      return;
    }

    setState(() {
      _saving = true;
      _errorMessage = null;
    });

    try {
      await AzureDevOpsAuthService.instance.saveCredentials(
        mode: _mode,
        token: token,
      );
      final ctx = await AzureDevOpsService.instance.getAuthStatus(
        updateSharedState: true,
      );
      if (!mounted) return;
      AppToast.success('Azure DevOps conectado como ${ctx.displayLabel}');
      _close(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _verifiedContext = null;
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _clearCredentials() async {
    await AzureDevOpsAuthService.instance.clearCredentials();
    if (!mounted) return;
    setState(() {
      _tokenCtrl.clear();
      _verifiedContext = null;
      _errorMessage = null;
    });
    AppToast.info('Credencial de Azure DevOps eliminada de este equipo.');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final currentUser = AzureDevOpsAuthService.resolveCurrentUser();

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: Container(
        width: 560,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.65)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.55 : 0.22),
              blurRadius: 28,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Cabecera con ConstellationHeader
            SizedBox(
              height: 68,
              child: ConstellationHeader(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.14),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.22),
                          ),
                        ),
                        child: const Icon(
                          Icons.vpn_key_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Credencial de Azure DevOps',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              'humanoseguros/SirWeb · Usuario local: ${currentUser.isEmpty ? "default" : currentUser}',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.78),
                                fontSize: 11.5,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Cerrar',
                        onPressed: () => _close(false),
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white,
                          size: 19,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_errorMessage != null) ...[
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: cs.errorContainer.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: cs.error.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.error_outline_rounded,
                            size: 18,
                            color: cs.error,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _errorMessage!,
                              style: TextStyle(
                                fontSize: 12,
                                color: cs.onErrorContainer,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],

                  if (_verifiedContext != null) ...[
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.green.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: Colors.green.withValues(alpha: 0.40),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.verified_user_rounded,
                            color: Colors.green,
                            size: 18,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Conectado como ${_verifiedContext!.displayLabel}',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  [
                                    if (_verifiedContext!.email != null)
                                      _verifiedContext!.email!,
                                    if (_verifiedContext!.source.isNotEmpty)
                                      _verifiedContext!.source,
                                  ].join(' · '),
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],

                  Text(
                    'Método de autenticación (Stateless por usuario)',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<AzureDevOpsAuthMode>(
                    segments: const [
                      ButtonSegment(
                        value: AzureDevOpsAuthMode.pat,
                        label: Text('PAT Personal (X-AzDo-Pat)'),
                        icon: Icon(Icons.key_rounded, size: 16),
                      ),
                      ButtonSegment(
                        value: AzureDevOpsAuthMode.bearer,
                        label: Text('Entra ID (X-AzDo-Bearer)'),
                        icon: Icon(Icons.badge_rounded, size: 16),
                      ),
                    ],
                    selected: {_mode},
                    onSelectionChanged: (selection) {
                      setState(() {
                        _mode = selection.first;
                        _verifiedContext = null;
                        _errorMessage = null;
                      });
                    },
                  ),
                  const SizedBox(height: 14),

                  TextField(
                    controller: _tokenCtrl,
                    obscureText: _obscureToken,
                    maxLines: 1,
                    decoration: InputDecoration(
                      labelText: _mode == AzureDevOpsAuthMode.pat
                          ? 'Personal Access Token (PAT)'
                          : 'Access Token de Microsoft Entra ID',
                      hintText: _mode == AzureDevOpsAuthMode.pat
                          ? 'Pega aquí tu PAT de Azure DevOps'
                          : 'Pega aquí el JWT Bearer token',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      isDense: true,
                      prefixIcon: Icon(
                        _mode == AzureDevOpsAuthMode.pat
                            ? Icons.lock_outline_rounded
                            : Icons.security_rounded,
                        size: 18,
                      ),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Pegar del portapapeles',
                            icon: const Icon(
                              Icons.content_paste_rounded,
                              size: 17,
                            ),
                            onPressed: _pasteFromClipboard,
                          ),
                          IconButton(
                            tooltip: _obscureToken ? 'Mostrar' : 'Ocultar',
                            icon: Icon(
                              _obscureToken
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                              size: 17,
                            ),
                            onPressed: () =>
                                setState(() => _obscureToken = !_obscureToken),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),

                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      _mode == AzureDevOpsAuthMode.pat
                          ? 'Permisos mínimos requeridos en el PAT: Work Items (Read & Write) y opcionalmente Build (Read) / Release (Read). El servidor MCPSirweb no almacena esta credencial.'
                          : 'Scope requerido para Entra ID: ${AzureDevOpsAuthService.entraIdScope}. Se enviará en cada solicitud mediante el header X-AzDo-Bearer.',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: cs.onSurfaceVariant,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.5)),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                children: [
                  TextButton.icon(
                    onPressed: (_testing || _saving) ? null : _clearCredentials,
                    icon: const Icon(Icons.delete_outline_rounded, size: 16),
                    label: const Text('Limpiar'),
                    style: TextButton.styleFrom(foregroundColor: cs.error),
                  ),
                  const Spacer(),
                  OutlinedButton.icon(
                    onPressed: (_testing || _saving) ? null : _testConnection,
                    icon: _testing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.wifi_tethering_rounded, size: 16),
                    label: const Text('Probar conexión'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: (_testing || _saving) ? null : _saveAndVerify,
                    icon: _saving
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.save_rounded, size: 16),
                    label: const Text('Guardar y verificar'),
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

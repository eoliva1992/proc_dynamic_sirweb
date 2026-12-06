import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/azure_devops_models.dart';
import '../providers/procedimientos_provider.dart';

/// Servicio stateless de almacenamiento local de credenciales de Azure DevOps.
///
/// El backend MCPSirweb NO persiste credenciales de usuarios; este servicio
/// conserva en `SharedPreferences` el modo (`pat` | `bearer`) y el token por
/// usuario local para adjuntarlo en cada request a `/tools/azure-devops/*`.
class AzureDevOpsAuthService {
  AzureDevOpsAuthService._();

  static final AzureDevOpsAuthService instance = AzureDevOpsAuthService._();

  static const String entraIdScope =
      '499b84ac-1321-427f-aa17-267ca6975798/.default';

  static const String _prefPrefixMode = 'azdo_auth_mode_';
  static const String _prefPrefixToken = 'azdo_auth_token_';

  AzureDevOpsCredentials? _cachedCredentials;
  String? _cachedUserKey;

  /// Contexto autenticado devuelto por `GET /tools/azure-devops/auth-status`.
  final ValueNotifier<AzureDevOpsAuthContext?> authContext =
      ValueNotifier<AzureDevOpsAuthContext?>(null);

  /// Indica si el usuario tiene una credencial configurada localmente.
  final ValueNotifier<bool> hasCredentials = ValueNotifier<bool>(false);

  /// Indica que la credencial fue rechazada/expiró y debe renovarse.
  final ValueNotifier<bool> needsRenewal = ValueNotifier<bool>(false);

  /// Último mensaje de error de autenticación o razón de expiración.
  final ValueNotifier<String?> lastAuthError = ValueNotifier<String?>(null);

  /// Normaliza un nombre de usuario a minúsculas sin dominio (ej. `eoliva`).
  static String normalizeUser(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final withoutDomain = trimmed.contains('\\')
        ? trimmed.split('\\').last
        : trimmed;
    final withoutAt = withoutDomain.contains('@')
        ? withoutDomain.split('@').first
        : withoutDomain;
    return withoutAt.trim().toLowerCase();
  }

  /// Usuario actual normalizado en minúsculas sin dominio.
  static String resolveCurrentUser() {
    final providerUser = procedimientosProvider.cdUsuario.trim();
    if (providerUser.isNotEmpty) {
      return normalizeUser(providerUser);
    }
    return normalizeUser(Platform.environment['USERNAME'] ?? '');
  }

  String _storageUserKey([String? explicitUser]) {
    final normalized = normalizeUser(explicitUser ?? resolveCurrentUser());
    return normalized.isEmpty ? 'default' : normalized;
  }

  /// Carga credenciales desde caché o `SharedPreferences`.
  Future<AzureDevOpsCredentials?> loadCredentials({String? user}) async {
    final userKey = _storageUserKey(user);
    if (_cachedCredentials != null && _cachedUserKey == userKey) {
      return _cachedCredentials;
    }

    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('$_prefPrefixToken$userKey')?.trim() ?? '';
    if (token.isEmpty) {
      _cachedCredentials = null;
      _cachedUserKey = userKey;
      hasCredentials.value = false;
      return null;
    }

    final mode = AzureDevOpsAuthMode.fromStorage(
      prefs.getString('$_prefPrefixMode$userKey'),
    );
    final creds = AzureDevOpsCredentials(mode: mode, token: token);
    _cachedCredentials = creds;
    _cachedUserKey = userKey;
    hasCredentials.value = true;
    return creds;
  }

  /// Guarda credencial local del usuario y limpia la bandera de expiración.
  Future<void> saveCredentials({
    required AzureDevOpsAuthMode mode,
    required String token,
    String? user,
  }) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('El token o PAT no puede estar vacío.');
    }

    final userKey = _storageUserKey(user);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_prefPrefixMode$userKey', mode.storageValue);
    await prefs.setString('$_prefPrefixToken$userKey', trimmed);

    _cachedCredentials = AzureDevOpsCredentials(mode: mode, token: trimmed);
    _cachedUserKey = userKey;
    hasCredentials.value = true;
    needsRenewal.value = false;
    lastAuthError.value = null;
  }

  /// Elimina la credencial guardada localmente.
  Future<void> clearCredentials({String? user}) async {
    final userKey = _storageUserKey(user);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_prefPrefixMode$userKey');
    await prefs.remove('$_prefPrefixToken$userKey');

    _cachedCredentials = null;
    _cachedUserKey = userKey;
    hasCredentials.value = false;
    authContext.value = null;
    needsRenewal.value = false;
    lastAuthError.value = null;
  }

  /// Construye los headers de autenticación (`X-AzDo-Pat` o `X-AzDo-Bearer`).
  /// Si se pasa [overrideCredentials], se usan esos headers sin persistirlos
  /// (útil para el botón "Probar conexión" antes de guardar).
  Future<Map<String, String>> buildAuthHeaders({
    AzureDevOpsCredentials? overrideCredentials,
    String? user,
  }) async {
    final creds = overrideCredentials ?? await loadCredentials(user: user);
    if (creds == null || !creds.isConfigured) {
      return const {};
    }
    return creds.toHeaders();
  }

  /// Actualiza el contexto autenticado cuando `GET /auth-status` responde OK.
  void setAuthenticatedContext(AzureDevOpsAuthContext context) {
    authContext.value = context;
    needsRenewal.value = false;
    lastAuthError.value = null;
  }

  /// Marca la credencial actual como expirada o rechazada.
  void markAuthExpired([String? reason]) {
    authContext.value = null;
    needsRenewal.value = true;
    lastAuthError.value = (reason != null && reason.trim().isNotEmpty)
        ? reason.trim()
        : 'Tu sesión o PAT de Azure DevOps ha expirado o fue rechazado.';
  }

  /// Reinicia caché en memoria (útil en pruebas o al cambiar de usuario).
  void resetInMemoryState() {
    _cachedCredentials = null;
    _cachedUserKey = null;
    authContext.value = null;
    hasCredentials.value = false;
    needsRenewal.value = false;
    lastAuthError.value = null;
  }
}

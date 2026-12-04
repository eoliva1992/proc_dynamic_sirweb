import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/deploy_ticket.dart';

/// Tipo de autenticación para operaciones de Git remoto.
enum GitAuthType {
  token,
  ssh,
  system;

  static GitAuthType fromString(String? val) {
    final lower = val?.toLowerCase().trim();
    if (lower == 'ssh') return GitAuthType.ssh;
    if (lower == 'system' || lower == 'gcm') return GitAuthType.system;
    return GitAuthType.token;
  }
}

/// Modelo con la configuración del repositorio Git remoto, local y credenciales.
class GitRepositoryConfig {
  /// Enlace remoto al servidor del repositorio (Azure DevOps, GitLab, GitHub, etc.)
  /// Representa `rutaRepositorio` en el ticket.
  final String rutaRepositorio;

  /// Ruta local en disco donde se encuentra clonado el repositorio Git (con `.git`).
  /// Es independiente del directorio raíz de archivos/exportación del ticket (`DeployTicket.rutaDirectorioLocal`).
  final String rutaDirectorioLocal;

  /// Tipo de autenticación:
  /// - `GitAuthType.token` (HTTPS con Personal Access Token)
  /// - `GitAuthType.ssh` (Clave privada SSH local)
  /// - `GitAuthType.system` (Git Credential Manager / Login interactivo en navegador)
  final GitAuthType authType;

  /// Usuario opcional para autenticación Basic con PAT (por defecto se usa 'pat' si está vacío).
  final String gitUsername;

  /// Token de acceso personal (PAT) almacenado en la app para autorización HTTPS.
  final String personalAccessToken;

  const GitRepositoryConfig({
    this.rutaRepositorio = '',
    this.rutaDirectorioLocal = '',
    this.authType = GitAuthType.token,
    this.gitUsername = '',
    this.personalAccessToken = '',
  });

  /// Indica si la configuración base (rutas) está completa para crear o enlazar ramas.
  bool get isConfigured =>
      rutaRepositorio.trim().isNotEmpty &&
      rutaDirectorioLocal.trim().isNotEmpty;

  /// Indica si está listo para realizar `git push` con autorización.
  bool get isPushReady {
    if (!isConfigured) return false;
    if (authType == GitAuthType.token) {
      return personalAccessToken.trim().isNotEmpty;
    }
    // Con SSH o Sistema (GCM) delega en el entorno local o login interactivo
    return true;
  }

  GitRepositoryConfig copyWith({
    String? rutaRepositorio,
    String? rutaDirectorioLocal,
    GitAuthType? authType,
    String? gitUsername,
    String? personalAccessToken,
  }) {
    return GitRepositoryConfig(
      rutaRepositorio: rutaRepositorio ?? this.rutaRepositorio,
      rutaDirectorioLocal: rutaDirectorioLocal ?? this.rutaDirectorioLocal,
      authType: authType ?? this.authType,
      gitUsername: gitUsername ?? this.gitUsername,
      personalAccessToken: personalAccessToken ?? this.personalAccessToken,
    );
  }
}

/// Resultado de resolver la ruta efectiva del repositorio Git local para un ticket.
class ResolvedGitRepoPath {
  final String path;
  final bool isTicketOverride;
  final bool isLegacyTicketFallback;

  const ResolvedGitRepoPath({
    required this.path,
    this.isTicketOverride = false,
    this.isLegacyTicketFallback = false,
  });
}

/// Servicio que gestiona la persistencia de la configuración del repositorio Git en disco.
class GitRepositoryConfigService {
  static final GitRepositoryConfigService _instance =
      GitRepositoryConfigService._();
  factory GitRepositoryConfigService() => _instance;
  GitRepositoryConfigService._();

  static const String _prefKeyRepoPath = 'git_repo_ruta_repositorio';
  static const String _prefKeyLocalPath = 'git_repo_ruta_directorio_local';
  static const String _prefKeyAuthType = 'git_repo_auth_type';
  static const String _prefKeyUsername = 'git_repo_auth_username';
  static const String _prefKeyToken = 'git_repo_personal_access_token';

  static String ticketLocalRepoOverridePrefKey(String ticketId) =>
      'git_ticket_local_repo_path_${ticketId.trim()}';

  GitRepositoryConfig? _cachedConfig;
  final Map<String, String> _ticketOverridesCache = {};

  /// Verifica de forma síncrona si una ruta existe y contiene un directorio o archivo `.git`
  /// (incluyendo soporte para git worktrees o repositorios anidados cuya raíz tenga `.git`).
  static bool hasDotGitSync(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return false;
    try {
      var current = Directory(trimmed);
      if (!current.existsSync()) return false;
      // Comprobar directamente en el directorio o subiendo niveles padre hasta la raíz
      while (true) {
        final dotGitPath = '${current.path}${Platform.pathSeparator}.git';
        final entityType = FileSystemEntity.typeSync(dotGitPath);
        if (entityType == FileSystemEntityType.directory ||
            entityType == FileSystemEntityType.file) {
          return true;
        }
        final parent = current.parent;
        if (parent.path == current.path) break;
        current = parent;
      }
    } catch (_) {}
    return false;
  }

  /// Obtiene la configuración guardada (o desde SharedPreferences)
  Future<GitRepositoryConfig> getConfig() async {
    if (_cachedConfig != null) {
      return _cachedConfig!;
    }

    final prefs = await SharedPreferences.getInstance();
    final repo = prefs.getString(_prefKeyRepoPath) ?? '';
    final local = prefs.getString(_prefKeyLocalPath) ?? '';
    final authStr = prefs.getString(_prefKeyAuthType) ?? 'token';
    final username = prefs.getString(_prefKeyUsername) ?? '';
    final token = prefs.getString(_prefKeyToken) ?? '';

    _cachedConfig = GitRepositoryConfig(
      rutaRepositorio: repo,
      rutaDirectorioLocal: local,
      authType: GitAuthType.fromString(authStr),
      gitUsername: username,
      personalAccessToken: token,
    );
    return _cachedConfig!;
  }

  /// Retorna la configuración cacheada en memoria si existe
  GitRepositoryConfig getConfigSync() {
    return _cachedConfig ?? const GitRepositoryConfig();
  }

  /// Obtiene el override opcional de ruta de repositorio Git local para un [ticketId] específico.
  Future<String?> getTicketLocalRepoOverride(String ticketId) async {
    final cleanId = ticketId.trim();
    if (cleanId.isEmpty) return null;
    if (_ticketOverridesCache.containsKey(cleanId)) {
      final val = _ticketOverridesCache[cleanId]!;
      return val.isEmpty ? null : val;
    }
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(ticketLocalRepoOverridePrefKey(cleanId));
    final cleanStored = stored?.trim() ?? '';
    _ticketOverridesCache[cleanId] = cleanStored;
    return cleanStored.isEmpty ? null : cleanStored;
  }

  /// Retorna de forma síncrona el override cacheado si ya fue cargado.
  String? getTicketLocalRepoOverrideSync(String ticketId) {
    final cleanId = ticketId.trim();
    if (cleanId.isEmpty) return null;
    final val = _ticketOverridesCache[cleanId]?.trim();
    return (val != null && val.isNotEmpty) ? val : null;
  }

  /// Guarda (o elimina si [localRepoPath] es nulo/vacío) un override de ruta de repositorio Git
  /// exclusivo para un [ticketId].
  Future<void> saveTicketLocalRepoOverride(
    String ticketId,
    String? localRepoPath,
  ) async {
    final cleanId = ticketId.trim();
    if (cleanId.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final cleanPath = localRepoPath?.trim() ?? '';
    if (cleanPath.isEmpty) {
      await prefs.remove(ticketLocalRepoOverridePrefKey(cleanId));
      _ticketOverridesCache[cleanId] = '';
    } else {
      await prefs.setString(ticketLocalRepoOverridePrefKey(cleanId), cleanPath);
      _ticketOverridesCache[cleanId] = cleanPath;
    }
  }

  /// Elimina el override de ruta Git específico de un ticket para volver a usar la ruta global.
  Future<void> clearTicketLocalRepoOverride(String ticketId) async {
    await saveTicketLocalRepoOverride(ticketId, null);
  }

  /// Resuelve la ruta efectiva del repositorio Git local para un [ticket] siguiendo prioridad estricta:
  /// 1. Override específico del ticket (`git_ticket_local_repo_path_{ticketId}`).
  /// 2. Ruta global del repositorio Git configurada (`config.rutaDirectorioLocal`).
  /// 3. Fallback seguro de retrocompatibilidad: SOLO si ambos están vacíos y `ticket.rutaDirectorioLocal`
  ///    apunta a un directorio existente que realmente contiene `.git` (nunca toma la carpeta raíz de archivos).
  Future<ResolvedGitRepoPath> resolveEffectiveLocalRepo(
    DeployTicket? ticket,
  ) async {
    final config = await getConfig();
    final ticketId = ticket?.id.trim() ?? '';
    if (ticketId.isNotEmpty) {
      final override = await getTicketLocalRepoOverride(ticketId);
      if (override != null && override.isNotEmpty) {
        return ResolvedGitRepoPath(path: override, isTicketOverride: true);
      }
    }

    if (config.rutaDirectorioLocal.trim().isNotEmpty) {
      return ResolvedGitRepoPath(path: config.rutaDirectorioLocal.trim());
    }

    final legacyTicketDir = ticket?.rutaDirectorioLocal?.trim() ?? '';
    if (legacyTicketDir.isNotEmpty && hasDotGitSync(legacyTicketDir)) {
      return ResolvedGitRepoPath(
        path: legacyTicketDir,
        isLegacyTicketFallback: true,
      );
    }

    return const ResolvedGitRepoPath(path: '');
  }

  /// Versión directa que devuelve solo el `String` de la ruta efectiva del repositorio Git local.
  Future<String> resolveEffectiveLocalRepoPath(DeployTicket? ticket) async {
    final resolved = await resolveEffectiveLocalRepo(ticket);
    return resolved.path;
  }

  /// Versión síncrona basada en caché para evaluaciones rápidas de UI (ej. habilitar botones).
  String resolveEffectiveLocalRepoPathSync(DeployTicket? ticket) {
    final ticketId = ticket?.id.trim() ?? '';
    if (ticketId.isNotEmpty) {
      final override = getTicketLocalRepoOverrideSync(ticketId);
      if (override != null && override.isNotEmpty) {
        return override;
      }
    }
    final config = getConfigSync();
    if (config.rutaDirectorioLocal.trim().isNotEmpty) {
      return config.rutaDirectorioLocal.trim();
    }
    final legacyTicketDir = ticket?.rutaDirectorioLocal?.trim() ?? '';
    if (legacyTicketDir.isNotEmpty && hasDotGitSync(legacyTicketDir)) {
      return legacyTicketDir;
    }
    return '';
  }

  /// Guarda una nueva configuración global de repositorio Git.
  Future<void> saveConfig({
    required String rutaRepositorio,
    required String rutaDirectorioLocal,
    GitAuthType authType = GitAuthType.token,
    String? gitUsername,
    String personalAccessToken = '',
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final effectiveUsername = (gitUsername ?? _cachedConfig?.gitUsername ?? '')
        .trim();
    await prefs.setString(_prefKeyRepoPath, rutaRepositorio.trim());
    await prefs.setString(_prefKeyLocalPath, rutaDirectorioLocal.trim());
    await prefs.setString(_prefKeyAuthType, authType.name);
    await prefs.setString(_prefKeyUsername, effectiveUsername);
    await prefs.setString(_prefKeyToken, personalAccessToken.trim());

    _cachedConfig = GitRepositoryConfig(
      rutaRepositorio: rutaRepositorio.trim(),
      rutaDirectorioLocal: rutaDirectorioLocal.trim(),
      authType: authType,
      gitUsername: effectiveUsername,
      personalAccessToken: personalAccessToken.trim(),
    );
  }

  /// Actualiza únicamente las credenciales de autenticación (conservando o actualizando opcionalmente `rutaRepositorio`).
  Future<GitRepositoryConfig> saveAuthCredentials({
    required GitAuthType authType,
    String gitUsername = '',
    String personalAccessToken = '',
    String? rutaRepositorio,
  }) async {
    final current = await getConfig();
    final nextRemote =
        (rutaRepositorio != null && rutaRepositorio.trim().isNotEmpty)
        ? rutaRepositorio.trim()
        : current.rutaRepositorio;
    await saveConfig(
      rutaRepositorio: nextRemote,
      rutaDirectorioLocal: current.rutaDirectorioLocal,
      authType: authType,
      gitUsername: gitUsername,
      personalAccessToken: personalAccessToken,
    );
    return _cachedConfig!;
  }

  /// Limpia la configuración
  Future<void> clearConfig() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefKeyRepoPath);
    await prefs.remove(_prefKeyLocalPath);
    await prefs.remove(_prefKeyAuthType);
    await prefs.remove(_prefKeyUsername);
    await prefs.remove(_prefKeyToken);
    _cachedConfig = const GitRepositoryConfig();
    _ticketOverridesCache.clear();
  }
}

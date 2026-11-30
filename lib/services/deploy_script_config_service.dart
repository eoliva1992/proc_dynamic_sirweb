import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/deploy_script_config.dart';

/// Servicio singleton que gestiona y persiste la configuración de generación
/// de scripts SQL para tickets de pase (comandos SQL*Plus/SQLcl, header y footer)
/// de forma independiente por cada tipo de artefacto.
class DeployScriptConfigService extends ChangeNotifier {
  static const String prefKey = 'deploy_script_generation_config';

  static final DeployScriptConfigService instance =
      DeployScriptConfigService._();

  DeployScriptConfigService._();

  /// Constructor para pruebas unitarias aisladas.
  DeployScriptConfigService.forTesting({DeployScriptConfig? initialConfig})
    : _config = initialConfig ?? DeployScriptConfig.defaults(),
      _loaded = true;

  DeployScriptConfig _config = DeployScriptConfig.defaults();
  bool _loaded = false;

  DeployScriptConfig get config => _config;
  bool get isLoaded => _loaded;

  /// Carga la configuración desde [SharedPreferences] si aún no se ha cargado.
  Future<DeployScriptConfig> ensureLoaded({bool forceReload = false}) async {
    if (_loaded && !forceReload) return _config;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefKey);
      if (raw != null && raw.trim().isNotEmpty) {
        _config = DeployScriptConfig.fromJsonString(raw);
      } else {
        _config = DeployScriptConfig.defaults();
      }
    } catch (_) {
      _config = DeployScriptConfig.defaults();
    }
    _loaded = true;
    notifyListeners();
    return _config;
  }

  /// Guarda una nueva configuración completa y la persiste en [SharedPreferences].
  Future<void> save(DeployScriptConfig nextConfig) async {
    _config = nextConfig;
    _loaded = true;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefKey, nextConfig.toJsonString());
    } catch (_) {}
  }

  /// Actualiza y persiste la configuración de un tipo específico de script.
  Future<void> saveTypeConfig(
    DeployScriptArtifactType type,
    DeployScriptTypeConfig typeConfig,
  ) async {
    await save(_config.copyWithType(type, typeConfig));
  }

  /// Restablece la configuración de un tipo específico a sus valores por defecto.
  Future<void> resetType(DeployScriptArtifactType type) async {
    await save(
      _config.copyWithType(type, DeployScriptTypeConfig.defaultFor(type)),
    );
  }

  /// Restablece toda la configuración de todos los tipos a sus valores por defecto.
  Future<void> resetAll() async {
    await save(DeployScriptConfig.defaults());
  }

  /// Aplica la configuración correspondiente a [category] sobre [content].
  String applyConfigForCategory(String category, String content) {
    return _config.applyForCategory(category, content);
  }
}

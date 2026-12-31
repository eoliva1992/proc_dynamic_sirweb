import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/copilot_models.dart';
import 'azure_devops_auth_service.dart';
import 'copilot_attachment_store.dart';

/// Persiste el historial de conversaciones de GitHub Copilot por Work Item
/// y por usuario en `SharedPreferences`, permitiendo retomar un análisis
/// existente o eliminar la conversación de un Work Item específico.
class CopilotConversationStore {
  CopilotConversationStore._();
  static final CopilotConversationStore instance = CopilotConversationStore._();

  static const String _convKeyPrefix = 'copilot_wi_conv_';
  static const String _draftKeyPrefix = 'copilot_wi_draft_';
  static const int _maxStoredMessages = 50;

  final Map<String, List<CopilotChatMessage>> _memoryCache =
      <String, List<CopilotChatMessage>>{};
  final Map<String, String> _draftCache = <String, String>{};

  String _userKey(String? user) => AzureDevOpsAuthService.normalizeUser(
    user ?? AzureDevOpsAuthService.resolveCurrentUser(),
  );

  String _storageKey(int workItemId, {String? user}) =>
      '$_convKeyPrefix${_userKey(user)}_$workItemId';

  String _draftStorageKey(int workItemId, {String? user}) =>
      '$_draftKeyPrefix${_userKey(user)}_$workItemId';

  /// Limpia únicamente el caché en memoria (útil en pruebas unitarias).
  void resetInMemoryState() {
    _memoryCache.clear();
    _draftCache.clear();
  }

  /// Carga los mensajes persistidos para [workItemId] del usuario actual.
  Future<List<CopilotChatMessage>> loadMessages(
    int workItemId, {
    String? user,
    bool forceReload = false,
  }) async {
    final key = _storageKey(workItemId, user: user);
    if (!forceReload && _memoryCache.containsKey(key)) {
      return List<CopilotChatMessage>.from(_memoryCache[key]!);
    }

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw == null || raw.trim().isEmpty) {
      _memoryCache[key] = const <CopilotChatMessage>[];
      return <CopilotChatMessage>[];
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        _memoryCache[key] = const <CopilotChatMessage>[];
        return <CopilotChatMessage>[];
      }
      final parsed = <CopilotChatMessage>[];
      for (final item in decoded) {
        if (item is Map) {
          parsed.add(
            CopilotChatMessage.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
      _memoryCache[key] = List<CopilotChatMessage>.unmodifiable(parsed);
      return List<CopilotChatMessage>.from(parsed);
    } catch (_) {
      _memoryCache[key] = const <CopilotChatMessage>[];
      return <CopilotChatMessage>[];
    }
  }

  /// Guarda los mensajes de [workItemId] (conservando como máximo los últimos
  /// [_maxStoredMessages] mensajes). Si [messages] está vacío, elimina la clave.
  Future<void> saveMessages(
    int workItemId,
    List<CopilotChatMessage> messages, {
    String? user,
  }) async {
    if (messages.isEmpty) {
      await deleteConversation(workItemId, user: user);
      return;
    }

    final trimmed = messages.length > _maxStoredMessages
        ? messages.sublist(messages.length - _maxStoredMessages)
        : List<CopilotChatMessage>.from(messages);

    final key = _storageKey(workItemId, user: user);
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(
      trimmed.map((m) => m.toJson()).toList(growable: false),
    );
    await prefs.setString(key, encoded);
    _memoryCache[key] = List<CopilotChatMessage>.unmodifiable(trimmed);

    final keptPaths = <String>{
      for (final m in trimmed)
        for (final a in m.attachments)
          if (a.localPath.trim().isNotEmpty) a.localPath,
    };
    await CopilotAttachmentStore.instance.pruneOrphanedAttachments(
      workItemId,
      keepLocalPaths: keptPaths,
    );
  }

  /// Elimina completamente la conversación guardada de [workItemId]
  /// junto con las imágenes adjuntas persistidas en disco y el borrador.
  Future<void> deleteConversation(int workItemId, {String? user}) async {
    final key = _storageKey(workItemId, user: user);
    final draftKey = _draftStorageKey(workItemId, user: user);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
    await prefs.remove(draftKey);
    _memoryCache.remove(key);
    _draftCache.remove(draftKey);
    await CopilotAttachmentStore.instance.deleteConversationAttachments(
      workItemId,
    );
  }

  /// Carga el borrador de texto guardado para [workItemId], o cadena vacía.
  Future<String> loadDraft(int workItemId, {String? user}) async {
    final key = _draftStorageKey(workItemId, user: user);
    if (_draftCache.containsKey(key)) {
      return _draftCache[key]!;
    }
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString(key) ?? '';
    _draftCache[key] = value;
    return value;
  }

  /// Guarda (o elimina si está vacío) el borrador de texto del compositor para [workItemId].
  Future<void> saveDraft(int workItemId, String text, {String? user}) async {
    final key = _draftStorageKey(workItemId, user: user);
    final prefs = await SharedPreferences.getInstance();
    if (text.trim().isEmpty) {
      await prefs.remove(key);
      _draftCache.remove(key);
      return;
    }
    await prefs.setString(key, text);
    _draftCache[key] = text;
  }

  /// Limpia el borrador guardado para [workItemId].
  Future<void> clearDraft(int workItemId, {String? user}) =>
      saveDraft(workItemId, '', user: user);

  /// Indica si existe una conversación guardada (con al menos 1 mensaje) para [workItemId].
  Future<bool> hasConversation(int workItemId, {String? user}) async {
    final msgs = await loadMessages(workItemId, user: user);
    return msgs.isNotEmpty;
  }
}

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/azure_devops_models.dart';
import '../models/deploy_ticket.dart';

/// Store reactivo y persistente (SharedPreferences) para Tickets de Despliegue
/// y Work Items de Azure DevOps anclados por el usuario.
///
/// Además de las listas ordenadas de IDs anclados, guarda snapshots JSON
/// locales para poder mostrar los elementos inmediatamente aunque queden fuera
/// de los filtros activos o mientras se refrescan por ID en segundo plano.
abstract final class PinnedItemsService {
  static const String _prefTicketsKey = 'deploy_tickets_pinned_v1';
  static const String _prefWorkItemsKey = 'azure_devops_work_items_pinned_v1';

  static final ValueNotifier<List<String>> _ticketIdsNotifier =
      ValueNotifier<List<String>>(const []);
  static final ValueNotifier<List<int>> _workItemIdsNotifier =
      ValueNotifier<List<int>>(const []);

  static final Map<String, DeployTicket> _ticketSnapshots = {};
  static final Map<int, AzureDevOpsWorkItemSummary> _workItemSnapshots = {};

  static bool _loaded = false;
  static Future<void>? _loadFuture;

  static ValueListenable<List<String>> get ticketIdsListenable =>
      _ticketIdsNotifier;
  static ValueListenable<List<int>> get workItemIdsListenable =>
      _workItemIdsNotifier;

  static List<String> get pinnedTicketIds => _ticketIdsNotifier.value;
  static List<int> get pinnedWorkItemIds => _workItemIdsNotifier.value;

  static bool isTicketPinned(String id) {
    final clean = id.trim();
    if (clean.isEmpty) return false;
    return _ticketIdsNotifier.value.contains(clean);
  }

  static bool isWorkItemPinned(int id) {
    if (id <= 0) return false;
    return _workItemIdsNotifier.value.contains(id);
  }

  static DeployTicket? getTicketSnapshot(String id) =>
      _ticketSnapshots[id.trim()];

  static AzureDevOpsWorkItemSummary? getWorkItemSnapshot(int id) =>
      _workItemSnapshots[id];

  /// Carga los anclados desde SharedPreferences (idempotente salvo `force`).
  static Future<void> load({bool force = false}) {
    if (_loaded && !force) return Future.value();
    if (!force && _loadFuture != null) return _loadFuture!;
    _loadFuture = _doLoad().whenComplete(() {
      _loadFuture = null;
    });
    return _loadFuture!;
  }

  static Future<void> _doLoad() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _loadTicketsFromPrefs(prefs);
      _loadWorkItemsFromPrefs(prefs);
      _loaded = true;
    } catch (_) {
      _loaded = true;
    }
  }

  static void _loadTicketsFromPrefs(SharedPreferences prefs) {
    final raw = prefs.getString(_prefTicketsKey);
    if (raw == null || raw.trim().isEmpty) {
      _ticketSnapshots.clear();
      _ticketIdsNotifier.value = const [];
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      final ids = <String>[];
      final seen = <String>{};
      final snapshots = <String, DeployTicket>{};

      if (decoded is Map) {
        final rawIds = decoded['ids'];
        if (rawIds is List) {
          for (final item in rawIds) {
            final id = item?.toString().trim() ?? '';
            if (id.isNotEmpty && seen.add(id)) {
              ids.add(id);
            }
          }
        }
        final rawSnaps = decoded['snapshots'];
        if (rawSnaps is Map) {
          for (final entry in rawSnaps.entries) {
            final id = entry.key.toString().trim();
            if (id.isEmpty || entry.value is! Map) continue;
            try {
              final map = Map<String, dynamic>.from(entry.value as Map);
              final ticket = DeployTicket.fromJson(map);
              if (ticket.id.isNotEmpty) {
                snapshots[ticket.id] = ticket;
              } else {
                snapshots[id] = ticket.copyWith(id: id);
              }
            } catch (_) {}
          }
        }
      } else if (decoded is List) {
        for (final item in decoded) {
          final id = item?.toString().trim() ?? '';
          if (id.isNotEmpty && seen.add(id)) {
            ids.add(id);
          }
        }
      }

      _ticketSnapshots
        ..clear()
        ..addAll(snapshots);
      _ticketIdsNotifier.value = List.unmodifiable(ids);
    } catch (_) {
      _ticketSnapshots.clear();
      _ticketIdsNotifier.value = const [];
    }
  }

  static void _loadWorkItemsFromPrefs(SharedPreferences prefs) {
    final raw = prefs.getString(_prefWorkItemsKey);
    if (raw == null || raw.trim().isEmpty) {
      _workItemSnapshots.clear();
      _workItemIdsNotifier.value = const [];
      return;
    }
    try {
      final decoded = jsonDecode(raw);
      final ids = <int>[];
      final seen = <int>{};
      final snapshots = <int, AzureDevOpsWorkItemSummary>{};

      if (decoded is Map) {
        final rawIds = decoded['ids'];
        if (rawIds is List) {
          for (final item in rawIds) {
            final id = item is int
                ? item
                : int.tryParse(item?.toString() ?? '');
            if (id != null && id > 0 && seen.add(id)) {
              ids.add(id);
            }
          }
        }
        final rawSnaps = decoded['snapshots'];
        if (rawSnaps is Map) {
          for (final entry in rawSnaps.entries) {
            final id = int.tryParse(entry.key.toString().trim());
            if (id == null || id <= 0 || entry.value is! Map) continue;
            try {
              final map = Map<String, dynamic>.from(entry.value as Map);
              final wi = AzureDevOpsWorkItemSummary.fromJson(map);
              snapshots[wi.id > 0 ? wi.id : id] = wi.id > 0
                  ? wi
                  : wi.copyWith(id: id);
            } catch (_) {}
          }
        }
      } else if (decoded is List) {
        for (final item in decoded) {
          final id = item is int ? item : int.tryParse(item?.toString() ?? '');
          if (id != null && id > 0 && seen.add(id)) {
            ids.add(id);
          }
        }
      }

      _workItemSnapshots
        ..clear()
        ..addAll(snapshots);
      _workItemIdsNotifier.value = List.unmodifiable(ids);
    } catch (_) {
      _workItemSnapshots.clear();
      _workItemIdsNotifier.value = const [];
    }
  }

  static Future<void> _persistTickets() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ids = _ticketIdsNotifier.value;
      if (ids.isEmpty) {
        await prefs.remove(_prefTicketsKey);
        return;
      }
      final snaps = <String, dynamic>{};
      for (final id in ids) {
        final snap = _ticketSnapshots[id];
        if (snap != null) {
          snaps[id] = snap.toJson();
        }
      }
      await prefs.setString(
        _prefTicketsKey,
        jsonEncode({'ids': ids, 'snapshots': snaps}),
      );
    } catch (_) {}
  }

  static Future<void> _persistWorkItems() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ids = _workItemIdsNotifier.value;
      if (ids.isEmpty) {
        await prefs.remove(_prefWorkItemsKey);
        return;
      }
      final snaps = <String, dynamic>{};
      for (final id in ids) {
        final snap = _workItemSnapshots[id];
        if (snap != null) {
          snaps[id.toString()] = snap.toJson();
        }
      }
      await prefs.setString(
        _prefWorkItemsKey,
        jsonEncode({'ids': ids, 'snapshots': snaps}),
      );
    } catch (_) {}
  }

  /// Ancla o desancla un ticket. Devuelve `true` si quedó anclado.
  static Future<bool> toggleTicketPin(DeployTicket ticket) async {
    final id = ticket.id.trim();
    if (id.isEmpty) return false;
    final next = List<String>.from(_ticketIdsNotifier.value);
    final bool nowPinned;
    if (next.remove(id)) {
      _ticketSnapshots.remove(id);
      nowPinned = false;
    } else {
      next.add(id);
      _ticketSnapshots[id] = ticket;
      nowPinned = true;
    }
    _ticketIdsNotifier.value = List.unmodifiable(next);
    await _persistTickets();
    return nowPinned;
  }

  /// Quita un ticket de los anclados (p. ej. al eliminarlo).
  static Future<void> unpinTicket(String id) async {
    final clean = id.trim();
    if (clean.isEmpty) return;
    if (!_ticketIdsNotifier.value.contains(clean)) return;
    final next = List<String>.from(_ticketIdsNotifier.value)..remove(clean);
    _ticketSnapshots.remove(clean);
    _ticketIdsNotifier.value = List.unmodifiable(next);
    await _persistTickets();
  }

  /// Actualiza el snapshot cacheado de un ticket si está anclado.
  static Future<void> updateTicketSnapshot(DeployTicket ticket) async {
    final id = ticket.id.trim();
    if (id.isEmpty || !isTicketPinned(id)) return;
    _ticketSnapshots[id] = ticket;
    await _persistTickets();
  }

  /// Reordena un ticket anclado siguiendo la convención de `ReorderableListView`
  /// (`oldIndex` → `newIndex`, ajustando `newIndex -= 1` cuando `oldIndex < newIndex`).
  static Future<bool> reorderPinnedTickets(int oldIndex, int newIndex) async {
    final current = _ticketIdsNotifier.value;
    if (oldIndex < 0 ||
        oldIndex >= current.length ||
        newIndex < 0 ||
        newIndex > current.length) {
      return false;
    }
    var targetIndex = newIndex;
    if (oldIndex < targetIndex) {
      targetIndex -= 1;
    }
    return movePinnedTicket(oldIndex, targetIndex);
  }

  /// Mueve un ticket anclado desde `fromIndex` hasta la posición final `toIndex`.
  static Future<bool> movePinnedTicket(int fromIndex, int toIndex) async {
    final current = _ticketIdsNotifier.value;
    if (fromIndex < 0 ||
        fromIndex >= current.length ||
        toIndex < 0 ||
        toIndex >= current.length ||
        fromIndex == toIndex) {
      return false;
    }
    final next = List<String>.from(current);
    final moved = next.removeAt(fromIndex);
    next.insert(toIndex, moved);
    _ticketIdsNotifier.value = List.unmodifiable(next);
    await _persistTickets();
    return true;
  }

  /// Ancla o desancla un Work Item. Devuelve `true` si quedó anclado.
  static Future<bool> toggleWorkItemPin(AzureDevOpsWorkItemSummary wi) async {
    if (wi.id <= 0) return false;
    final next = List<int>.from(_workItemIdsNotifier.value);
    final bool nowPinned;
    if (next.remove(wi.id)) {
      _workItemSnapshots.remove(wi.id);
      nowPinned = false;
    } else {
      next.add(wi.id);
      _workItemSnapshots[wi.id] = wi;
      nowPinned = true;
    }
    _workItemIdsNotifier.value = List.unmodifiable(next);
    await _persistWorkItems();
    return nowPinned;
  }

  /// Quita un Work Item de los anclados.
  static Future<void> unpinWorkItem(int id) async {
    if (id <= 0) return;
    if (!_workItemIdsNotifier.value.contains(id)) return;
    final next = List<int>.from(_workItemIdsNotifier.value)..remove(id);
    _workItemSnapshots.remove(id);
    _workItemIdsNotifier.value = List.unmodifiable(next);
    await _persistWorkItems();
  }

  /// Actualiza el snapshot cacheado de un Work Item si está anclado.
  static Future<void> updateWorkItemSnapshot(
    AzureDevOpsWorkItemSummary wi,
  ) async {
    if (wi.id <= 0 || !isWorkItemPinned(wi.id)) return;
    _workItemSnapshots[wi.id] = wi;
    await _persistWorkItems();
  }

  /// Reordena un Work Item anclado siguiendo la convención de `ReorderableListView`.
  static Future<bool> reorderPinnedWorkItems(int oldIndex, int newIndex) async {
    final current = _workItemIdsNotifier.value;
    if (oldIndex < 0 ||
        oldIndex >= current.length ||
        newIndex < 0 ||
        newIndex > current.length) {
      return false;
    }
    var targetIndex = newIndex;
    if (oldIndex < targetIndex) {
      targetIndex -= 1;
    }
    return movePinnedWorkItem(oldIndex, targetIndex);
  }

  /// Mueve un Work Item anclado desde `fromIndex` hasta la posición final `toIndex`.
  static Future<bool> movePinnedWorkItem(int fromIndex, int toIndex) async {
    final current = _workItemIdsNotifier.value;
    if (fromIndex < 0 ||
        fromIndex >= current.length ||
        toIndex < 0 ||
        toIndex >= current.length ||
        fromIndex == toIndex) {
      return false;
    }
    final next = List<int>.from(current);
    final moved = next.removeAt(fromIndex);
    next.insert(toIndex, moved);
    _workItemIdsNotifier.value = List.unmodifiable(next);
    await _persistWorkItems();
    return true;
  }

  /// Limpia estado en memoria para pruebas unitarias y de widgets.
  @visibleForTesting
  static void resetForTesting() {
    _loaded = false;
    _loadFuture = null;
    _ticketSnapshots.clear();
    _workItemSnapshots.clear();
    _ticketIdsNotifier.value = const [];
    _workItemIdsNotifier.value = const [];
  }
}

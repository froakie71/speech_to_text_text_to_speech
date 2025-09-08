import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/history_item.dart';

class HistoryRepository {
  static const _storageKey = 'history_v2';
  static const _legacyKey = 'history_v1';

  Future<List<HistoryItem>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final text = prefs.getString(_storageKey);
    if (text != null && text.isNotEmpty) {
      try {
        final list = (jsonDecode(text) as List)
            .map((e) => HistoryItem.fromJson(e as Map<String, dynamic>))
            .toList();
        return list;
      } catch (_) {
        // fall through to migration attempt
      }
    }

    // Attempt one-time migration from legacy storage
    final legacy = prefs.getString(_legacyKey);
    if (legacy == null || legacy.isEmpty) return [];
    try {
      final list = _parseLegacy(legacy);
      // Persist as v2 and remove legacy
      await saveAll(list);
      await prefs.remove(_legacyKey);
      return list;
    } catch (_) {
      return [];
    }
  }

  List<HistoryItem> _parseLegacy(String jsonText) {
    final raw = jsonDecode(jsonText) as List<dynamic>;
    return raw.map((e) {
      final m = e as Map<String, dynamic>;
      final createdAtStr = (m['createdAt'] ?? '') as String;
      final created = DateTime.tryParse(createdAtStr) ?? DateTime.now();
      return HistoryItem(
        id: (m['id'] ?? DateTime.now().microsecondsSinceEpoch.toString()) as String,
        createdAt: created,
        from: (m['from'] ?? 'en') as String,
        to: (m['to'] ?? 'en') as String,
        original: (m['original'] ?? '') as String,
        translated: (m['translated'] ?? '') as String,
        // Legacy had no category; default to ideas
        category: NoteCategory.ideas,
      );
    }).toList();
  }

  Future<void> saveAll(List<HistoryItem> items) async {
    final prefs = await SharedPreferences.getInstance();
    final data = jsonEncode(items.map((e) => e.toJson()).toList());
    await prefs.setString(_storageKey, data);
  }

  Future<void> add(HistoryItem item) async {
    final items = await load();
    items.insert(0, item);
    await saveAll(items);
  }

  Future<void> delete(String id) async {
    final items = await load();
    items.removeWhere((e) => e.id == id);
    await saveAll(items);
  }

  Future<void> clear() async {
    await saveAll([]);
  }
}

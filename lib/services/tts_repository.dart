import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/tts_item.dart';

class TtsRepository {
  static const _storageKey = 'tts_items_v1';

  Future<List<TtsItem>> loadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final text = prefs.getString(_storageKey);
    if (text == null || text.isEmpty) return [];
    try {
      final list = (jsonDecode(text) as List)
          .map((e) => TtsItem.fromJson(e as Map<String, dynamic>))
          .toList();
      list.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return list;
    } catch (_) {
      return [];
    }
  }

  Future<void> saveAll(List<TtsItem> items) async {
    final prefs = await SharedPreferences.getInstance();
    final data = jsonEncode(items.map((e) => e.toJson()).toList());
    await prefs.setString(_storageKey, data);
  }

  Future<void> add(TtsItem item) async {
    final items = await loadAll();
    items.insert(0, item);
    await saveAll(items);
  }

  Future<void> update(TtsItem updated) async {
    final items = await loadAll();
    final idx = items.indexWhere((e) => e.id == updated.id);
    if (idx >= 0) {
      items[idx] = updated;
      await saveAll(items);
    }
  }

  Future<void> delete(String id) async {
    final items = await loadAll();
    items.removeWhere((e) => e.id == id);
    await saveAll(items);
  }

  Future<void> toggleFavorite(String id) async {
    final items = await loadAll();
    final idx = items.indexWhere((e) => e.id == id);
    if (idx >= 0) {
      final it = items[idx];
      items[idx] = it.copyWith(favorite: !it.favorite);
      await saveAll(items);
    }
  }

  Future<List<TtsItem>> search(String query) async {
    final items = await loadAll();
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return items;
    return items
        .where((e) => e.text.toLowerCase().contains(q) || (e.voiceName ?? '').toLowerCase().contains(q))
        .toList();
  }
}

import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

class OfflineStore {
  static const _kCatalog = 'offline_catalog_json';
  static const _kQueue = 'offline_rides_queue';

  static Future<void> saveCatalogRaw(String rawJson) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kCatalog, rawJson);
  }

  static Future<OfflineCatalogData?> loadCatalog() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kCatalog);
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return OfflineCatalogData.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  static Future<int> pendingQueueCount() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_kQueue) ?? []).length;
  }

  static Future<int> enqueueRide(Map<String, dynamic> payload) async {
    final prefs = await SharedPreferences.getInstance();
    final queue = prefs.getStringList(_kQueue) ?? [];
    queue.add(jsonEncode(payload));
    await prefs.setStringList(_kQueue, queue);
    return queue.length;
  }

  static Future<List<Map<String, dynamic>>> loadQueue() async {
    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList(_kQueue) ?? [];
    return rawList
        .map((e) => jsonDecode(e) as Map<String, dynamic>)
        .toList();
  }

  static Future<void> clearQueue() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kQueue);
  }
}

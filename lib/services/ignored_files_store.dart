import 'package:shared_preferences/shared_preferences.dart';

class IgnoredFilesStore {
  static const _prefsKey = 'ignored_files';

  static Future<Set<String>> load() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_prefsKey) ?? const []).toSet();
  }

  static Future<Set<String>> add(String path) async {
    final prefs = await SharedPreferences.getInstance();
    final updated = (prefs.getStringList(_prefsKey) ?? const []).toSet()..add(path);
    await prefs.setStringList(_prefsKey, updated.toList());
    return updated;
  }

  static Future<Set<String>> remove(String path) async {
    final prefs = await SharedPreferences.getInstance();
    final updated = (prefs.getStringList(_prefsKey) ?? const []).toSet()..remove(path);
    await prefs.setStringList(_prefsKey, updated.toList());
    return updated;
  }

  static Future<Set<String>> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
    return <String>{};
  }
}

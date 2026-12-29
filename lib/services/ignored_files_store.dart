import 'package:shared_preferences/shared_preferences.dart';

class IgnoredFilesStore {
  static const _prefsKey = 'ignored_files';

  static Future<Set<String>> load() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(_prefsKey) ?? const []).toSet();
  }

  static Future<Set<String>> add(String path) => addAll([path]);

  static Future<Set<String>> addAll(Iterable<String> paths) async {
    final prefs = await SharedPreferences.getInstance();
    final updated = (prefs.getStringList(_prefsKey) ?? const []).toSet()..addAll(paths);
    await prefs.setStringList(_prefsKey, updated.toList());
    return updated;
  }

  static Future<Set<String>> remove(String path) => removeAll([path]);

  static Future<Set<String>> removeAll(Iterable<String> paths) async {
    final prefs = await SharedPreferences.getInstance();
    final updated = (prefs.getStringList(_prefsKey) ?? const []).toSet()..removeAll(paths);
    await prefs.setStringList(_prefsKey, updated.toList());
    return updated;
  }

  static Future<Set<String>> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
    return <String>{};
  }
}

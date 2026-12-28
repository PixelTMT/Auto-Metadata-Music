import 'dart:io';
import 'package:path_provider/path_provider.dart';

class CacheStore {
  static Future<String> resolvePath() async {
    try {
      final supportDir = await getApplicationSupportDirectory();
      return "${supportDir.path}/.musicmeta/cache.json";
    } catch (_) {
      final appData = Platform.environment['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        return "$appData/MusicMeta/.musicmeta/cache.json";
      }
      return "${Directory.systemTemp.path}/MusicMeta/.musicmeta/cache.json";
    }
  }

  static Future<int> sizeBytes([String? path]) async {
    final target = path ?? await resolvePath();
    var total = 0;
    for (final candidate in [File(target), File(_tmpPath(target))]) {
      if (await candidate.exists()) {
        total += await candidate.length();
      }
    }
    return total;
  }

  static Future<bool> delete([String? path]) async {
    final target = path ?? await resolvePath();
    var deleted = false;
    for (final candidate in [File(target), File(_tmpPath(target))]) {
      if (await candidate.exists()) {
        await candidate.delete();
        deleted = true;
      }
    }
    return deleted;
  }

  static String _tmpPath(String cachePath) {
    final sep = cachePath.lastIndexOf(RegExp(r'[/\\]'));
    final dot = cachePath.lastIndexOf('.');
    if (dot > sep) {
      return '${cachePath.substring(0, dot)}.tmp';
    }
    return '$cachePath.tmp';
  }
}

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:path_provider/path_provider.dart';
import '../ffi/musicmeta_bridge.dart';

class ScanSyncResult {
  final List<Map<String, dynamic>> files;
  final int added;
  final int updated;
  final int removed;

  const ScanSyncResult({
    required this.files,
    required this.added,
    required this.updated,
    required this.removed,
  });

  bool get hasChanges => added > 0 || updated > 0 || removed > 0;
}

class ScanCacheStore {
  static const Set<String> audioExtensions = {
    '.mp3',
    '.flac',
    '.m4a',
    '.mp4',
    '.ogg',
    '.oga',
    '.opus',
  };

  static bool isAudioPath(String path) {
    final dot = path.lastIndexOf('.');
    if (dot == -1) return false;
    return audioExtensions.contains(path.substring(dot).toLowerCase());
  }

  static Future<String> resolvePath() async {
    try {
      final supportDir = await getApplicationSupportDirectory();
      return "${supportDir.path}/.musicmeta/scan_cache.json";
    } catch (_) {
      final appData = Platform.environment['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        return "$appData/MusicMeta/.musicmeta/scan_cache.json";
      }
      return "${Directory.systemTemp.path}/MusicMeta/.musicmeta/scan_cache.json";
    }
  }

  static Future<List<Map<String, dynamic>>?> load(String rootDir, [String? path]) async {
    if (rootDir.isEmpty) return null;
    final target = path ?? await resolvePath();
    final file = File(target);
    if (!await file.exists()) return null;
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      if (decoded['root']?.toString() != rootDir) return null;
      final files = decoded['files'];
      if (files is! List) return null;
      return files.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(String rootDir, List<dynamic> files, [String? path]) async {
    if (rootDir.isEmpty) return;
    final target = path ?? await resolvePath();
    final file = File(target);
    await file.parent.create(recursive: true);
    final tmp = File(_tmpPath(target));
    final payload = jsonEncode({'root': rootDir, 'files': files});
    await tmp.writeAsString(payload);
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(target);
  }

  static Future<Map<String, dynamic>> attachStat(Map<String, dynamic> fileItem) async {
    final path = (fileItem['path'] ?? '').toString();
    if (path.isEmpty) return fileItem;
    try {
      final stat = await File(path).stat();
      if (stat.type == FileSystemEntityType.file) {
        return {
          ...fileItem,
          'size': stat.size,
          'mtime_ms': stat.modified.millisecondsSinceEpoch,
        };
      }
    } catch (_) {}
    return fileItem;
  }

  static Future<List<Map<String, dynamic>>> attachStats(List<dynamic> rawFiles) {
    final list = rawFiles
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    return Isolate.run(() {
      return list.map((item) {
        final path = (item['path'] ?? '').toString();
        if (path.isEmpty) return item;
        try {
          final stat = File(path).statSync();
          if (stat.type == FileSystemEntityType.file) {
            item['size'] = stat.size;
            item['mtime_ms'] = stat.modified.millisecondsSinceEpoch;
          }
        } catch (_) {}
        return item;
      }).toList();
    });
  }

  /// Incrementally reconciles [existingFiles] with disk under [rootDir] by checking
  /// file existence, byte size, and mtime, calling readFile only for added/changed files.
  static Future<ScanSyncResult> syncDirectory(
    String rootDir,
    List<dynamic> existingFiles, {
    Map<String, dynamic> Function(String path, String root)? readFileOverride,
  }) async {
    final cachedList = existingFiles
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    if (readFileOverride != null) {
      return _syncDirectorySync(rootDir, cachedList, readFileOverride);
    }

    return Isolate.run(() {
      MusicMetaBridge? bridge;
      return _syncDirectorySync(rootDir, cachedList, (path, root) {
        bridge ??= MusicMetaBridge();
        return bridge!.readFile(path, root);
      });
    });
  }

  static ScanSyncResult _syncDirectorySync(
    String rootDir,
    List<Map<String, dynamic>> cachedList,
    Map<String, dynamic> Function(String path, String root) readFile,
  ) {
    final cachedByPath = <String, Map<String, dynamic>>{};
    for (final item in cachedList) {
      final path = (item['path'] ?? '').toString();
      if (path.isNotEmpty) {
        cachedByPath[path] = item;
      }
    }

    final nextFiles = <Map<String, dynamic>>[];
    final seenPaths = <String>{};
    final visitedDirs = <String>{};
    final stack = <Directory>[Directory(rootDir)];
    var added = 0;
    var updated = 0;

    while (stack.isNotEmpty) {
      final dir = stack.removeLast();
      String canonicalDir;
      try {
        canonicalDir = dir.resolveSymbolicLinksSync();
      } catch (_) {
        canonicalDir = dir.path;
      }
      if (!visitedDirs.add(canonicalDir)) continue;

      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(recursive: false, followLinks: true);
      } catch (_) {
        continue;
      }

      for (final entity in entries) {
        try {
          final stat = entity.statSync();
          if (stat.type == FileSystemEntityType.directory) {
            stack.add(Directory(entity.path));
          } else if (stat.type == FileSystemEntityType.file && isAudioPath(entity.path)) {
            final path = entity.path;
            seenPaths.add(path);
            final size = stat.size;
            final mtimeMs = stat.modified.millisecondsSinceEpoch;
            final cached = cachedByPath[path];

            if (cached != null && cached['size'] == size && cached['mtime_ms'] == mtimeMs) {
              nextFiles.add(cached);
            } else {
              final fresh = readFile(path, rootDir);
              if (!fresh.containsKey('error')) {
                fresh['size'] = size;
                fresh['mtime_ms'] = mtimeMs;
                nextFiles.add(fresh);
                if (cached == null) {
                  added++;
                } else {
                  updated++;
                }
              } else if (cached != null) {
                nextFiles.add(cached);
              }
            }
          }
        } catch (_) {
          // Skip inaccessible entries without aborting the sync.
        }
      }
    }

    var removed = 0;
    for (final path in cachedByPath.keys) {
      if (!seenPaths.contains(path)) {
        removed++;
      }
    }

    return ScanSyncResult(
      files: nextFiles,
      added: added,
      updated: updated,
      removed: removed,
    );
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

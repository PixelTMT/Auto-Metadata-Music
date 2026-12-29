import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicmeta_app/services/scan_cache_store.dart';

void main() {
  test('ScanCacheStore saves, loads for matching root, and ignores mismatched root', () async {
    final dir = await Directory.systemTemp.createTemp('musicmeta_scan_cache_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final cachePath = '${dir.path}/scan_cache.json';
    final files = [
      {
        'path': '/music/a.mp3',
        'relpath': 'a.mp3',
        'tags': {'title': 'Song A', 'artist': 'Artist A'},
        'has_cover': false,
        'size': 123,
        'mtime_ms': 1000,
      },
    ];

    await ScanCacheStore.save('/music', files, cachePath);

    final loaded = await ScanCacheStore.load('/music', cachePath);
    expect(loaded, isNotNull);
    expect(loaded!.length, 1);
    expect(loaded.first['path'], '/music/a.mp3');

    expect(await ScanCacheStore.load('/other_music', cachePath), isNull);
  });

  test('ScanCacheStore.syncDirectory detects added, updated, removed, and skips unchanged files', () async {
    final root = await Directory.systemTemp.createTemp('musicmeta_sync_');
    addTearDown(() async {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    final sep = Platform.pathSeparator;
    final subDir = Directory('${root.path}${sep}sub')..createSync();
    final unchangedFile = File('${root.path}${sep}unchanged.mp3')..writeAsBytesSync([1, 2, 3, 4]);
    final updatedFile = File('${subDir.path}${sep}updated.flac')..writeAsBytesSync([10, 20]);
    final removedFile = File('${root.path}${sep}removed.mp3')..writeAsBytesSync([5, 6]);
    // Non-audio file should be ignored
    File('${root.path}${sep}readme.txt').writeAsStringSync('ignore me');

    final initialReads = <String>[];
    final initialSync = await ScanCacheStore.syncDirectory(
      root.path,
      const [],
      readFileOverride: (path, rootPath) {
        initialReads.add(path);
        return {
          'path': path,
          'relpath': path.substring(rootPath.length + 1),
          'tags': <String, dynamic>{},
          'has_cover': false,
        };
      },
    );

    expect(initialSync.added, 3);
    expect(initialSync.updated, 0);
    expect(initialSync.removed, 0);
    expect(initialSync.files.length, 3);
    expect(initialReads.length, 3);

    // Modify one file, delete one file, add one new file in a new subfolder
    updatedFile.writeAsBytesSync([10, 20, 30, 40, 50]);
    removedFile.deleteSync();
    final newSubDir = Directory('${root.path}${sep}new_album')..createSync();
    final addedFile = File('${newSubDir.path}${sep}fresh.ogg')..writeAsBytesSync([7, 8, 9]);

    final secondReads = <String>[];
    final secondSync = await ScanCacheStore.syncDirectory(
      root.path,
      initialSync.files,
      readFileOverride: (path, rootPath) {
        secondReads.add(path);
        return {
          'path': path,
          'relpath': path.substring(rootPath.length + 1),
          'tags': {'title': 'Updated'},
          'has_cover': false,
        };
      },
    );

    expect(secondSync.added, 1);
    expect(secondSync.updated, 1);
    expect(secondSync.removed, 1);
    expect(secondSync.files.length, 3);
    // Unchanged file must NOT be re-read
    expect(secondReads.contains(unchangedFile.path), isFalse);
    expect(secondReads, containsAll([updatedFile.path, addedFile.path]));
    expect(
      secondSync.files.map((e) => e['path']),
      unorderedEquals([unchangedFile.path, updatedFile.path, addedFile.path]),
    );
  });
}

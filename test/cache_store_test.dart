import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicmeta_app/services/cache_store.dart';

void main() {
  test('CacheStore reports size and deletes cache and temp files', () async {
    final dir = await Directory.systemTemp.createTemp('musicmeta_cache_test_');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    final cachePath = '${dir.path}/cache.json';
    final tmpPath = '${dir.path}/cache.tmp';

    expect(await CacheStore.sizeBytes(cachePath), 0);
    expect(await CacheStore.delete(cachePath), isFalse);

    await File(cachePath).writeAsString('{"fingerprints":{}}');
    await File(tmpPath).writeAsString('partial');

    expect(await CacheStore.sizeBytes(cachePath), greaterThan(0));
    expect(await CacheStore.delete(cachePath), isTrue);
    expect(await File(cachePath).exists(), isFalse);
    expect(await File(tmpPath).exists(), isFalse);
    expect(await CacheStore.sizeBytes(cachePath), 0);
    expect(await CacheStore.delete(cachePath), isFalse);
  });
}

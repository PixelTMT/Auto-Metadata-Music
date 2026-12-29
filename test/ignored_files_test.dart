import 'package:flutter_test/flutter_test.dart';
import 'package:musicmeta_app/services/ignored_files_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('IgnoredFilesStore adds, deduplicates, removes, and clears paths', () async {
    expect(await IgnoredFilesStore.load(), isEmpty);

    await IgnoredFilesStore.add('/music/random_yt.mp3');
    await IgnoredFilesStore.add('/music/random_yt.mp3');
    await IgnoredFilesStore.add('/music/unknown.flac');

    expect(
      await IgnoredFilesStore.load(),
      equals({'/music/random_yt.mp3', '/music/unknown.flac'}),
    );

    await IgnoredFilesStore.remove('/music/random_yt.mp3');
    expect(await IgnoredFilesStore.load(), equals({'/music/unknown.flac'}));

    await IgnoredFilesStore.clear();
    expect(await IgnoredFilesStore.load(), isEmpty);

    await IgnoredFilesStore.addAll(['/music/a.mp3', '/music/b.mp3', '/music/a.mp3']);
    expect(await IgnoredFilesStore.load(), equals({'/music/a.mp3', '/music/b.mp3'}));

    await IgnoredFilesStore.removeAll(['/music/a.mp3', '/music/missing.mp3']);
    expect(await IgnoredFilesStore.load(), equals({'/music/b.mp3'}));
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicmeta_app/screens/bulk_match_screen.dart';
import 'package:musicmeta_app/screens/file_detail_screen.dart';
import 'package:musicmeta_app/screens/scan_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const narrowSize = Size(300, 560);

  Future<void> pumpAtNarrowSize(WidgetTester tester, Widget child) async {
    await tester.binding.setSurfaceSize(narrowSize);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
        home: child,
      ),
    );
  }

  testWidgets('ScanScreen renders without overflow or crushed titles at 300px width', (tester) async {
    SharedPreferences.setMockInitialValues({
      'ignored_files': ['/music/ignored_track_with_a_long_filename.mp3'],
    });
    ScanScreenState.savedDir = '';
    ScanScreenState.skipTagged = true;
    ScanScreenState.cachedFiles = [
      {
        'path': '/music/01_long_track_name_for_narrow_android_screen.mp3',
        'relpath': '01_long_track_name_for_narrow_android_screen.mp3',
        'tags': {'title': 'Track Title', 'artist': ''},
        'has_cover': false,
      },
      {
        'path': '/music/02_another_file.flac',
        'relpath': '02_another_file.flac',
        'tags': <String, dynamic>{},
        'has_cover': false,
      },
    ];
    addTearDown(() {
      ScanScreenState.cachedFiles = [];
      ScanScreenState.savedDir = '';
    });

    await pumpAtNarrowSize(tester, const ScanScreen());
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    final titleFinder = find.text('01_long_track_name_for_narrow_android_screen.mp3');
    expect(titleFinder, findsOneWidget);
    final titleBox = tester.getRect(titleFinder);
    expect(titleBox.width, greaterThan(100));
    expect(titleBox.bottom, lessThanOrEqualTo(narrowSize.height));

    // Selection mode should also fit without overflow at 300px width.
    await tester.tap(find.byIcon(Icons.checklist));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Ignore (0)'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    // Ignored Files dialog should not overflow at 300px width.
    await tester.tap(find.byTooltip('Ignored Files'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Ignored Files (1)'), findsOneWidget);
  });

  testWidgets('BulkMatchScreen renders without overflow at 300px width', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await pumpAtNarrowSize(
      tester,
      const BulkMatchScreen(
        rootPath: '/music',
        cachePath: '/tmp/cache.json',
        appKey: 'test-key',
        initialFiles: [
          {
            'path': '/music/very_long_song_filename_in_bulk_match.mp3',
            'relpath': 'very_long_song_filename_in_bulk_match.mp3',
            'tags': <String, dynamic>{},
            'has_cover': false,
          },
        ],
        initialIgnoredPaths: {},
        needsFullRescan: false,
        ignoreIgnoredFiles: true,
        ignoreAlreadyTagged: false,
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final titleFinder = find.text('very_long_song_filename_in_bulk_match.mp3');
    expect(titleFinder, findsOneWidget);
    expect(tester.getRect(titleFinder).width, greaterThan(100));
    expect(find.text('Skip Cover Art'), findsOneWidget);

    // Selection mode bottom bar should fit at 300px width.
    await tester.tap(find.byIcon(Icons.checklist));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('FileDetailScreen renders without overflow at 300px width', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await pumpAtNarrowSize(
      tester,
      const FileDetailScreen(
        filePath: '/music/very_long_track_name_detail_screen.mp3',
        rootPath: '/music',
        cachePath: '/tmp/cache.json',
        appKey: 'test-key',
      ),
    );
    // Loading state with CircularProgressIndicator fits cleanly without overflow.
    await tester.pump();
    expect(tester.takeException(), isNull);

    for (var i = 0; i < 40 && find.text('Retry').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(tester.takeException(), isNull);
    expect(find.text('Retry'), findsOneWidget);
  });
}

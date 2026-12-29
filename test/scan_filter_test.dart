import 'package:flutter_test/flutter_test.dart';
import 'package:musicmeta_app/screens/scan_screen.dart';

void main() {
  final sampleFiles = [
    {
      'path': '/music/untagged.mp3',
      'relpath': 'untagged.mp3',
      'tags': <String, dynamic>{},
      'has_cover': false,
    },
    {
      'path': '/music/partial.mp3',
      'relpath': 'partial.mp3',
      'tags': {'title': 'Only Title'},
      'has_cover': false,
    },
    {
      'path': '/music/tagged.mp3',
      'relpath': 'tagged.mp3',
      'tags': {'title': 'Full Song', 'artist': 'Full Artist'},
      'has_cover': true,
    },
    {
      'path': '/music/tagged_nocover.mp3',
      'relpath': 'tagged_nocover.mp3',
      'tags': {'title': 'No Cover Song', 'artist': 'Some Artist'},
      'has_cover': false,
    },
    {
      'path': '/music/ignored.mp3',
      'relpath': 'ignored.mp3',
      'tags': <String, dynamic>{},
      'has_cover': false,
    },
  ];

  test('skipTagged hides newly tagged files immediately without rescanning', () {
    final files = sampleFiles.map((e) => Map<String, dynamic>.from(e)).toList();

    final withSkip = filterAndSortScanFiles(
      files,
      ignoredFiles: {'/music/ignored.mp3'},
      skipTagged: true,
      searchQuery: '',
      filterMode: 'all',
      sortBy: 'path',
    );
    expect(
      withSkip.map((e) => e['path']),
      equals(['/music/partial.mp3', '/music/untagged.mp3']),
    );

    // Simulate single-file refresh after applying tags to untagged.mp3
    files[0] = {
      'path': '/music/untagged.mp3',
      'relpath': 'untagged.mp3',
      'tags': {'title': 'Identified', 'artist': 'Artist'},
      'has_cover': true,
    };

    final afterApply = filterAndSortScanFiles(
      files,
      ignoredFiles: {'/music/ignored.mp3'},
      skipTagged: true,
      searchQuery: '',
      filterMode: 'all',
      sortBy: 'path',
    );
    expect(afterApply.map((e) => e['path']), equals(['/music/partial.mp3']));

    // Toggling skipTagged off reveals all non-ignored files in-memory
    final withoutSkip = filterAndSortScanFiles(
      files,
      ignoredFiles: {'/music/ignored.mp3'},
      skipTagged: false,
      searchQuery: '',
      filterMode: 'all',
      sortBy: 'path',
    );
    expect(
      withoutSkip.map((e) => e['path']),
      equals([
        '/music/partial.mp3',
        '/music/tagged.mp3',
        '/music/tagged_nocover.mp3',
        '/music/untagged.mp3',
      ]),
    );
  });

  test('Partially Tagged filter excludes fully tagged and untagged files', () {
    final partial = filterAndSortScanFiles(
      sampleFiles,
      ignoredFiles: const {},
      skipTagged: false,
      searchQuery: '',
      filterMode: 'tagged',
      sortBy: 'path',
    );
    expect(partial.map((e) => e['path']), equals(['/music/partial.mp3']));
  });
}

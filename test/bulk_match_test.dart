import 'package:flutter_test/flutter_test.dart';
import 'package:musicmeta_app/models/bulk_match_item.dart';

void main() {
  group('selectBulkTargetFiles', () {
    final files = [
      {
        'path': '/music/untagged.mp3',
        'relpath': 'untagged.mp3',
        'tags': <String, dynamic>{},
      },
      {
        'path': '/music/partial.mp3',
        'relpath': 'partial.mp3',
        'tags': {'title': 'Only Title'},
      },
      {
        'path': '/music/tagged.mp3',
        'relpath': 'tagged.mp3',
        'tags': {'title': 'Song', 'artist': 'Artist'},
      },
      {
        'path': '/music/ignored.mp3',
        'relpath': 'ignored.mp3',
        'tags': <String, dynamic>{},
      },
    ];
    final ignored = {'/music/ignored.mp3'};

    test('ignores both ignored list and already tagged by default', () {
      final selected = selectBulkTargetFiles(
        files,
        ignoredFiles: ignored,
        ignoreIgnoredFiles: true,
        ignoreAlreadyTagged: true,
      );
      expect(
        selected.map((e) => e['path']),
        equals(['/music/untagged.mp3', '/music/partial.mp3']),
      );
    });

    test('can include ignored files when ignoreIgnoredFiles is false', () {
      final selected = selectBulkTargetFiles(
        files,
        ignoredFiles: ignored,
        ignoreIgnoredFiles: false,
        ignoreAlreadyTagged: true,
      );
      expect(
        selected.map((e) => e['path']),
        equals(['/music/untagged.mp3', '/music/partial.mp3', '/music/ignored.mp3']),
      );
    });

    test('can include already tagged files when ignoreAlreadyTagged is false', () {
      final selected = selectBulkTargetFiles(
        files,
        ignoredFiles: ignored,
        ignoreIgnoredFiles: true,
        ignoreAlreadyTagged: false,
      );
      expect(
        selected.map((e) => e['path']),
        equals(['/music/untagged.mp3', '/music/partial.mp3', '/music/tagged.mp3']),
      );
    });
  });

  group('BulkMatchItem thresholds, choices, and ignore state', () {
    BulkMatchItem makeItem(String confidence, {bool withError = false}) {
      final item = BulkMatchItem(
        fileItem: {'path': '/music/$confidence.mp3', 'relpath': '$confidence.mp3'},
      );
      item.setProposal({
        'confidence': confidence,
        'source': 'acoustid+musicbrainz',
        if (withError) 'error': 'lookup failed',
        'candidates': [
          {
            'title': 'First Choice',
            'artist': 'Artist A',
            'release_id': 'rel-1',
            'fields': {'title': 'First Choice', 'artist': 'Artist A'},
            'changes': {
              'title': {'old': null, 'new': 'First Choice'},
            },
          },
          {
            'title': 'Second Choice',
            'artist': 'Artist B',
            'release_id': 'rel-2',
            'fields': {'title': 'Second Choice', 'artist': 'Artist B'},
            'changes': {
              'title': {'old': null, 'new': 'Second Choice'},
            },
          },
        ],
      });
      return item;
    }

    test('applies threshold rules accurately', () {
      final high = makeItem('high');
      final medium = makeItem('medium');
      final low = makeItem('low');
      final none = makeItem('none');
      final err = makeItem('high', withError: true);

      expect(high.isEligibleForApply(ApplyThreshold.highOnly), isTrue);
      expect(medium.isEligibleForApply(ApplyThreshold.highOnly), isFalse);
      expect(low.isEligibleForApply(ApplyThreshold.highOnly), isFalse);

      expect(high.isEligibleForApply(ApplyThreshold.mediumAndHigher), isTrue);
      expect(medium.isEligibleForApply(ApplyThreshold.mediumAndHigher), isTrue);
      expect(low.isEligibleForApply(ApplyThreshold.mediumAndHigher), isFalse);

      expect(high.isEligibleForApply(ApplyThreshold.lowAndHigher), isTrue);
      expect(medium.isEligibleForApply(ApplyThreshold.lowAndHigher), isTrue);
      expect(low.isEligibleForApply(ApplyThreshold.lowAndHigher), isTrue);

      expect(none.isEligibleForApply(ApplyThreshold.lowAndHigher), isFalse);
      expect(err.isEligibleForApply(ApplyThreshold.lowAndHigher), isFalse);
    });

    test('switching candidate updates fields, changes, and releaseId', () {
      final item = makeItem('medium');
      expect(item.selectedReleaseId, 'rel-1');
      expect(item.selectedFields['title'], 'First Choice');

      item.selectedCandidateIndex = 1;
      expect(item.selectedReleaseId, 'rel-2');
      expect(item.selectedFields['title'], 'Second Choice');
      expect(item.selectedChanges['title']['new'], 'Second Choice');
    });

    test('ignored, unchecked, or applied items are excluded from apply', () {
      final item = makeItem('high');
      expect(item.isEligibleForApply(ApplyThreshold.highOnly), isTrue);

      item.ignored = true;
      expect(item.isEligibleForApply(ApplyThreshold.highOnly), isFalse);
      item.ignored = false;

      item.included = false;
      expect(item.isEligibleForApply(ApplyThreshold.highOnly), isFalse);
      item.included = true;

      item.applied = true;
      expect(item.isEligibleForApply(ApplyThreshold.highOnly), isFalse);
    });

    test('selectCandidate resets applied/cover warning state and finds alternate cover candidate', () async {
      final item = makeItem('high');
      item.applied = true;
      item.coverWarning = 'Cover art HTTP 404';
      item.alternateCoverCandidateIndex = 1;

      final altIdx = await findAlternateCoverCandidateIndex(
        item,
        (releaseId) async => releaseId == 'rel-2',
      );
      expect(altIdx, 1);

      item.selectCandidate(1);
      expect(item.selectedCandidateIndex, 1);
      expect(item.applied, isFalse);
      expect(item.coverWarning, isNull);
      expect(item.alternateCoverCandidateIndex, isNull);
      expect(item.isEligibleForApply(ApplyThreshold.highOnly), isTrue);
    });
  });
}

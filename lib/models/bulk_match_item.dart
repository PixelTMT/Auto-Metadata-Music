enum ApplyThreshold {
  highOnly('High only'),
  mediumAndHigher('Medium & higher'),
  lowAndHigher('Low & higher (All)');

  const ApplyThreshold(this.label);
  final String label;
}

bool isFileAlreadyTagged(Map<String, dynamic> fileItem) {
  final tags = fileItem['tags'];
  if (tags is! Map) return false;
  final title = (tags['title'] ?? '').toString().trim();
  final artist = (tags['artist'] ?? '').toString().trim();
  return title.isNotEmpty && artist.isNotEmpty;
}

List<Map<String, dynamic>> selectBulkTargetFiles(
  List<dynamic> allFiles, {
  required Set<String> ignoredFiles,
  required bool ignoreIgnoredFiles,
  required bool ignoreAlreadyTagged,
  int? maxFiles,
}) {
  if (maxFiles != null && maxFiles <= 0) return const [];
  final result = <Map<String, dynamic>>[];
  for (final raw in allFiles) {
    if (raw is! Map) continue;
    final item = Map<String, dynamic>.from(raw);
    final path = (item['path'] ?? '').toString();
    if (path.isEmpty) continue;
    if (ignoreIgnoredFiles && ignoredFiles.contains(path)) continue;
    if (ignoreAlreadyTagged && isFileAlreadyTagged(item)) continue;
    result.add(item);
    if (maxFiles != null && result.length >= maxFiles) break;
  }
  return result;
}

class BulkMatchItem {
  final Map<String, dynamic> fileItem;
  Map<String, dynamic>? proposal;
  bool needsRepair;
  int selectedCandidateIndex;
  bool included;
  bool ignored;
  bool applied;
  bool hasCover;
  bool isRetrying;
  String? applyError;
  String? coverWarning;
  int? alternateCoverCandidateIndex;

  BulkMatchItem({
    required this.fileItem,
    this.proposal,
    this.needsRepair = false,
    this.selectedCandidateIndex = 0,
    bool? included,
    this.ignored = false,
    this.applied = false,
    bool? hasCover,
    this.isRetrying = false,
    this.applyError,
    this.coverWarning,
    this.alternateCoverCandidateIndex,
  })  : included = included ?? _defaultIncluded(proposal),
        hasCover = hasCover ?? (fileItem['has_cover'] == true);

  static bool _defaultIncluded(Map<String, dynamic>? proposal) {
    if (proposal == null) return false;
    final err = proposal['error']?.toString();
    if (err != null && err.isNotEmpty) return false;
    final conf = (proposal['confidence'] ?? 'none').toString();
    return conf == 'high' || conf == 'medium' || conf == 'low';
  }

  String get path => (fileItem['path'] ?? '').toString();
  String get relpath => (fileItem['relpath'] ?? path).toString();

  String? get errorMessage {
    final err = proposal?['error']?.toString();
    return (err != null && err.isNotEmpty) ? err : null;
  }

  String get confidence => (proposal?['confidence'] ?? 'none').toString();
  String get source => (proposal?['source'] ?? '').toString();

  List<Map<String, dynamic>> get candidates {
    final raw = proposal?['candidates'];
    if (raw is! List) return const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Map<String, dynamic>? get selectedCandidate {
    final list = candidates;
    if (list.isEmpty || selectedCandidateIndex < 0 || selectedCandidateIndex >= list.length) {
      return null;
    }
    return list[selectedCandidateIndex];
  }

  Map<String, dynamic> get selectedFields {
    final fields = selectedCandidate?['fields'] ?? proposal?['proposed'];
    return fields is Map ? Map<String, dynamic>.from(fields) : const {};
  }

  Map<String, dynamic> get selectedChanges {
    final changes = selectedCandidate?['changes'] ?? proposal?['changes'];
    return changes is Map ? Map<String, dynamic>.from(changes) : const {};
  }

  String? get selectedReleaseId {
    final id = selectedCandidate?['release_id'] ?? proposal?['release_id'];
    final s = id?.toString();
    return (s != null && s.isNotEmpty) ? s : null;
  }

  bool get hasMatch =>
      errorMessage == null &&
      selectedFields.isNotEmpty &&
      (confidence == 'high' || confidence == 'medium' || confidence == 'low');

  bool get missingCover => coverWarning != null || !hasCover;

  bool matchesFilter(String filter) {
    if (filter == 'all') return true;
    if (filter == 'none') {
      return errorMessage != null || applyError != null || confidence == 'none';
    }
    if (filter == 'no_cover') {
      return missingCover;
    }
    return errorMessage == null && confidence == filter;
  }

  bool matchesSearch(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (relpath.toLowerCase().contains(q)) return true;

    final tags = fileItem['tags'];
    if (tags is Map) {
      final existingTitle = (tags['title'] ?? '').toString().toLowerCase();
      final existingArtist = (tags['artist'] ?? '').toString().toLowerCase();
      if (existingTitle.contains(q) || existingArtist.contains(q)) return true;
    }

    final cand = selectedCandidate;
    if (cand != null) {
      final title = (cand['title'] ?? '').toString().toLowerCase();
      final artist = (cand['artist'] ?? '').toString().toLowerCase();
      final release = (cand['release_title'] ?? '').toString().toLowerCase();
      if (title.contains(q) || artist.contains(q) || release.contains(q)) {
        return true;
      }
    }
    return false;
  }

  void setProposal(Map<String, dynamic> res, {bool repairNeeded = false}) {
    proposal = res;
    needsRepair = repairNeeded;
    selectedCandidateIndex = 0;
    applied = false;
    applyError = null;
    coverWarning = null;
    alternateCoverCandidateIndex = null;
    included = _defaultIncluded(res);
  }

  void selectCandidate(int index) {
    if (index < 0 || index >= candidates.length || index == selectedCandidateIndex) return;
    selectedCandidateIndex = index;
    applied = false;
    applyError = null;
    coverWarning = null;
    alternateCoverCandidateIndex = null;
  }

  /// Returns distinct non-selected candidate entries that carry a release_id.
  List<({int index, String releaseId, Map<String, dynamic> candidate})>
      alternateReleaseCandidates() {
    final list = candidates;
    final currentRel = selectedReleaseId;
    final seenReleaseIds = <String>{?currentRel};
    final out = <({int index, String releaseId, Map<String, dynamic> candidate})>[];

    for (var i = 0; i < list.length; i++) {
      if (i == selectedCandidateIndex) continue;
      final relId = (list[i]['release_id'] ?? '').toString();
      if (relId.isEmpty || !seenReleaseIds.add(relId)) continue;
      out.add((index: i, releaseId: relId, candidate: list[i]));
    }
    return out;
  }

  bool matchesThreshold(ApplyThreshold threshold) {
    switch (threshold) {
      case ApplyThreshold.highOnly:
        return confidence == 'high';
      case ApplyThreshold.mediumAndHigher:
        return confidence == 'high' || confidence == 'medium';
      case ApplyThreshold.lowAndHigher:
        return confidence == 'high' || confidence == 'medium' || confidence == 'low';
    }
  }

  bool isEligibleForApply(ApplyThreshold threshold) {
    return !ignored && !applied && included && hasMatch && matchesThreshold(threshold);
  }
}

Future<int?> findAlternateCoverCandidateIndex(
  BulkMatchItem item,
  Future<bool> Function(String releaseId) hasCoverArt,
) async {
  for (final alt in item.alternateReleaseCandidates()) {
    if (await hasCoverArt(alt.releaseId)) {
      return alt.index;
    }
  }
  return null;
}

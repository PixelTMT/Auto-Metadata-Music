import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../ffi/musicmeta_bridge.dart';
import '../models/bulk_match_item.dart';
import '../services/audio_preview_player.dart';
import '../services/ignored_files_store.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/audio_preview_bar.dart';

class BulkMatchScreen extends StatefulWidget {
  final String rootPath;
  final String cachePath;
  final String appKey;
  final String? userKey;
  final String? userAgent;
  final List<Map<String, dynamic>> initialFiles;
  final Set<String> initialIgnoredPaths;
  final bool needsFullRescan;
  final bool ignoreIgnoredFiles;
  final bool ignoreAlreadyTagged;
  final int? maxFiles;

  const BulkMatchScreen({
    super.key,
    required this.rootPath,
    required this.cachePath,
    required this.appKey,
    this.userKey,
    this.userAgent,
    required this.initialFiles,
    required this.initialIgnoredPaths,
    required this.needsFullRescan,
    required this.ignoreIgnoredFiles,
    required this.ignoreAlreadyTagged,
    this.maxFiles,
  });

  @override
  State<BulkMatchScreen> createState() => _BulkMatchScreenState();
}

class _BulkMatchScreenState extends State<BulkMatchScreen> {
  // MusicBrainz enforces a 1.1s global throttle in Rust, while fingerprinting,
  // AcoustID lookups, cache hits, and tag/cover writes run concurrently across workers.
  static const int _matchConcurrency = 3;
  static const int _applyConcurrency = 4;

  final MusicMetaBridge _bridge = MusicMetaBridge();
  final List<BulkMatchItem> _items = [];
  final Set<String> _appliedPaths = {};
  final Map<String, bool> _coverExistsCache = {};
  late Set<String> _ignoredPaths;

  bool _isMatching = true;
  bool _cancelMatchRequested = false;
  int _matchTotal = 0;
  int _matchDone = 0;
  String _currentFileLabel = '';
  String _phaseMessage = 'Preparing files...';

  bool _isApplying = false;
  bool _cancelApplyRequested = false;
  int _applyTotal = 0;
  int _applyDone = 0;

  String _confidenceFilter = 'all'; // all, high, medium, low, none, no_cover
  String _searchQuery = '';
  bool _filtersExpanded = true;
  final TextEditingController _searchController = TextEditingController();
  bool _isSelectionMode = false;
  final Set<String> _selectedPaths = {};
  ApplyThreshold _threshold = ApplyThreshold.highOnly;
  bool _noCover = false;

  @override
  void initState() {
    super.initState();
    _ignoredPaths = Set<String>.from(widget.initialIgnoredPaths);
    _runMatching();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _runWorkerPool<T>(
    List<T> items,
    int concurrency,
    Future<void> Function(T item) task,
    bool Function() shouldStop,
  ) async {
    if (items.isEmpty) return;
    var nextIndex = 0;
    final workerCount = math.min(concurrency, items.length);

    Future<void> worker() async {
      while (!shouldStop() && mounted) {
        final idx = nextIndex;
        if (idx >= items.length) break;
        nextIndex++;
        await task(items[idx]);
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));
  }

  Future<void> _matchSingleItem(BulkMatchItem item) async {
    try {
      final repairNeeded = await _bridge.checkRepairAsync(item.path);
      if (!mounted) return;

      // Reuses the shared on-disk cache.json just like single-file FileDetailScreen.
      final res = await MusicMetaBridge.processFileShared(
        path: item.path,
        root: widget.rootPath,
        cachePath: widget.cachePath,
        appKey: widget.appKey,
        userKey: widget.userKey,
        userAgent: widget.userAgent,
      );
      if (!mounted) return;
      item.setProposal(res, repairNeeded: repairNeeded);
    } catch (e) {
      item.setProposal({'error': e.toString(), 'confidence': 'none'});
    }
  }

  Future<void> _runMatching() async {
    List<Map<String, dynamic>> targets;
    if (widget.needsFullRescan) {
      setState(() {
        _phaseMessage = 'Scanning all audio files in folder...';
      });
      final scanRes = await _bridge.scanDirAsync(widget.rootPath, false);
      if (!mounted || _cancelMatchRequested) return;
      if (scanRes.containsKey('error')) {
        setState(() {
          _isMatching = false;
          _phaseMessage = 'Scan error: ${scanRes['error']}';
        });
        return;
      }
      targets = selectBulkTargetFiles(
        (scanRes['files'] as List?) ?? const [],
        ignoredFiles: _ignoredPaths,
        ignoreIgnoredFiles: widget.ignoreIgnoredFiles,
        ignoreAlreadyTagged: widget.ignoreAlreadyTagged,
        maxFiles: widget.maxFiles,
      );
    } else {
      targets = widget.initialFiles;
    }

    if (!mounted) return;
    setState(() {
      _matchTotal = targets.length;
      _matchDone = 0;
      _phaseMessage = targets.isEmpty
          ? 'No files to match with the selected options.'
          : 'Matching files in parallel (cache reused)...';
    });

    await _runWorkerPool<Map<String, dynamic>>(
      targets,
      _matchConcurrency,
      (fileItem) async {
        if (_cancelMatchRequested || !mounted) return;
        final path = (fileItem['path'] ?? '').toString();
        final relpath = (fileItem['relpath'] ?? path).toString();
        setState(() {
          _currentFileLabel = relpath;
        });

        final item = BulkMatchItem(
          fileItem: fileItem,
          ignored: _ignoredPaths.contains(path),
        );
        await _matchSingleItem(item);

        if (!mounted) return;
        setState(() {
          _items.add(item);
          _matchDone++;
        });
      },
      () => _cancelMatchRequested,
    );

    if (!mounted) return;
    setState(() {
      _isMatching = false;
      _currentFileLabel = '';
      _phaseMessage = _cancelMatchRequested
          ? 'Matching stopped ($_matchDone of $_matchTotal processed).'
          : 'Matched $_matchDone of $_matchTotal file(s).';
    });
  }

  Future<void> _retrySingleItem(BulkMatchItem item) async {
    if (item.isRetrying || _isMatching || _isApplying) return;
    setState(() => item.isRetrying = true);

    if (item.errorMessage != null) {
      await _matchSingleItem(item);
    } else if (item.applyError != null) {
      await _applySingleItem(item, checkAlternateCovers: true);
    }

    if (!mounted) return;
    setState(() => item.isRetrying = false);
  }

  Future<void> _retryAllErrors() async {
    if (_isMatching || _isApplying) return;
    final matchErrors = _items.where((i) => !i.ignored && i.errorMessage != null).toList();
    final applyErrors =
        _items.where((i) => !i.ignored && i.errorMessage == null && i.applyError != null).toList();

    if (matchErrors.isEmpty && applyErrors.isEmpty) return;

    if (matchErrors.isNotEmpty) {
      setState(() {
        _isMatching = true;
        _cancelMatchRequested = false;
        _matchTotal = matchErrors.length;
        _matchDone = 0;
        _phaseMessage = 'Retrying ${matchErrors.length} failed match(es)...';
      });

      await _runWorkerPool<BulkMatchItem>(
        matchErrors,
        _matchConcurrency,
        (item) async {
          if (_cancelMatchRequested || !mounted) return;
          setState(() {
            item.isRetrying = true;
            _currentFileLabel = item.relpath;
          });
          await _matchSingleItem(item);
          if (!mounted) return;
          setState(() {
            item.isRetrying = false;
            _matchDone++;
          });
        },
        () => _cancelMatchRequested,
      );

      if (!mounted) return;
      setState(() {
        _isMatching = false;
        _currentFileLabel = '';
        _phaseMessage = _cancelMatchRequested
            ? 'Retry stopped ($_matchDone of $_matchTotal retried).'
            : 'Retried $_matchDone failed match(es).';
      });
    }

    if (applyErrors.isNotEmpty && !_cancelMatchRequested && mounted) {
      await _runApplyBatch(applyErrors);
    }
  }

  Future<bool> _checkCoverArtExists(String releaseId) async {
    final cached = _coverExistsCache[releaseId];
    if (cached != null) return cached;

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    var exists = false;
    try {
      final uri = Uri.parse('https://coverartarchive.org/release/$releaseId/front-500');
      final req = await client.headUrl(uri).timeout(const Duration(seconds: 8));
      final ua = widget.userAgent?.trim();
      req.headers.set(
        HttpHeaders.userAgentHeader,
        (ua != null && ua.isNotEmpty) ? ua : 'MusicMeta/0.1',
      );
      final resp = await req.close().timeout(const Duration(seconds: 8));
      await resp.drain<void>();
      exists = resp.statusCode >= 200 && resp.statusCode < 400;
    } catch (_) {
      exists = false;
    } finally {
      client.close();
    }
    _coverExistsCache[releaseId] = exists;
    return exists;
  }

  Future<({bool success, bool hasCoverWarn, BulkMatchItem? altCoverItem})> _applySingleItem(
    BulkMatchItem item, {
    required bool checkAlternateCovers,
  }) async {
    try {
      await AudioPreviewPlayer.instance.stopIfPlaying(item.path);
      final selectedRelId = item.selectedReleaseId;
      final res = await _bridge.applyProposalAsync(
        item.path,
        item.selectedFields,
        selectedRelId,
        _noCover,
        widget.userAgent,
      );
      if (!mounted) return (success: false, hasCoverWarn: false, altCoverItem: null);

      if (res['success'] == true) {
        await MusicMetaBridge.notifyMediaScanner(item.path);
        if (!mounted) return (success: false, hasCoverWarn: false, altCoverItem: null);

        final coverErr = res['cover_error']?.toString();
        final missingReleaseForCover =
            !_noCover && (selectedRelId == null || selectedRelId.isEmpty);
        final hasCoverWarn =
            !_noCover && ((coverErr != null && coverErr.isNotEmpty) || missingReleaseForCover);

        int? altIdx;
        if (hasCoverWarn && checkAlternateCovers && item.alternateReleaseCandidates().isNotEmpty) {
          altIdx = await findAlternateCoverCandidateIndex(item, _checkCoverArtExists);
          if (!mounted) return (success: false, hasCoverWarn: false, altCoverItem: null);
        }

        setState(() {
          item.applied = true;
          item.applyError = null;
          if (!_noCover && !hasCoverWarn) {
            item.hasCover = true;
          }
          item.coverWarning = hasCoverWarn
              ? (coverErr != null && coverErr.isNotEmpty
                  ? coverErr
                  : 'No release cover art on selected choice')
              : null;
          item.alternateCoverCandidateIndex = altIdx;
          _appliedPaths.add(item.path);
        });
        return (
          success: true,
          hasCoverWarn: hasCoverWarn,
          altCoverItem: altIdx != null ? item : null,
        );
      } else {
        setState(() {
          item.applyError = res['error']?.toString() ?? 'Failed to apply tags.';
        });
        return (success: false, hasCoverWarn: false, altCoverItem: null);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          item.applyError = e.toString();
        });
      }
      return (success: false, hasCoverWarn: false, altCoverItem: null);
    }
  }

  Future<void> _toggleIgnore(BulkMatchItem item) async {
    final willIgnore = !item.ignored;
    final updated = willIgnore
        ? await IgnoredFilesStore.add(item.path)
        : await IgnoredFilesStore.remove(item.path);
    if (!mounted) return;
    setState(() {
      _ignoredPaths = updated;
      item.ignored = willIgnore;
    });
    if (willIgnore) {
      showAppSnackBar(
        context,
        'Ignored "${item.relpath}"',
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => _toggleIgnore(item),
        ),
      );
    }
  }

  Future<void> _ignoreItemsBatch(List<BulkMatchItem> targets, bool ignore) async {
    if (targets.isEmpty) return;
    final paths = targets.map((e) => e.path).toList();
    final updated = ignore
        ? await IgnoredFilesStore.addAll(paths)
        : await IgnoredFilesStore.removeAll(paths);
    if (!mounted) return;
    setState(() {
      _ignoredPaths = updated;
      for (final item in targets) {
        item.ignored = ignore;
      }
      _selectedPaths.clear();
      _isSelectionMode = false;
    });
    showAppSnackBar(
      context,
      ignore
          ? 'Ignored ${targets.length} file(s)'
          : 'Un-ignored ${targets.length} file(s)',
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => _ignoreItemsBatch(targets, !ignore),
      ),
    );
  }

  Future<void> _repairItem(BulkMatchItem item, StateSetter setSheetState) async {
    await AudioPreviewPlayer.instance.stopIfPlaying(item.path);
    final ok = await _bridge.repairFileAsync(item.path);
    if (!mounted) return;
    if (!ok) {
      showAppSnackBar(context, 'Failed to repair file.');
      return;
    }
    final res = await MusicMetaBridge.processFileShared(
      path: item.path,
      root: widget.rootPath,
      cachePath: widget.cachePath,
      appKey: widget.appKey,
      userKey: widget.userKey,
      userAgent: widget.userAgent,
    );
    if (!mounted) return;
    setState(() {
      item.setProposal(res, repairNeeded: false);
    });
    setSheetState(() {});
  }

  Future<void> _showCandidateReviewSheet(BulkMatchItem item) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            final candidates = item.candidates;
            final changes = item.selectedChanges;

            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.78,
              minChildSize: 0.45,
              maxChildSize: 0.95,
              builder: (context, scrollController) {
                return ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.all(16),
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.relpath,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                        ),
                        IconButton(
                          icon: Icon(item.ignored ? Icons.visibility : Icons.visibility_off_outlined),
                          tooltip: item.ignored ? 'Un-ignore file' : 'Ignore file',
                          onPressed: _isApplying
                              ? null
                              : () async {
                                  await _toggleIgnore(item);
                                  setSheetState(() {});
                                },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    AudioPreviewBar(
                      fixedPath: item.path,
                      fixedLabel: item.relpath,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _confidenceChip(item),
                        if (item.source.isNotEmpty)
                          Text('Source: ${item.source}', style: const TextStyle(color: Colors.grey)),
                      ],
                    ),
                    if (item.needsRepair) ...[
                      const SizedBox(height: 12),
                      Card(
                        color: Colors.orange.shade900,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Stray ID3 Header Detected',
                                  style: TextStyle(fontWeight: FontWeight.bold)),
                              const SizedBox(height: 4),
                              const Text(
                                  'This MP4/M4A file has an accidental ID3 header prepended. Repairing restores the file byte-exact.'),
                              const SizedBox(height: 8),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.white,
                                  foregroundColor: Colors.black,
                                ),
                                onPressed: _isApplying ? null : () => _repairItem(item, setSheetState),
                                child: const Text('Repair File Now'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (item.errorMessage != null || item.applyError != null) ...[
                      const SizedBox(height: 12),
                      Card(
                        color: Colors.red.shade900.withValues(alpha: 0.45),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.errorMessage ?? item.applyError ?? '',
                                style: const TextStyle(color: Colors.redAccent),
                              ),
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                onPressed: (_isMatching || _isApplying || item.isRetrying)
                                    ? null
                                    : () async {
                                        await _retrySingleItem(item);
                                        if (context.mounted) setSheetState(() {});
                                      },
                                icon: item.isRetrying
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      )
                                    : const Icon(Icons.refresh),
                                label: Text(item.isRetrying ? 'Retrying...' : 'Retry'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Text(
                      'Match Choices (${candidates.length})',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    if (candidates.isEmpty)
                      const Card(
                        child: Padding(
                          padding: EdgeInsets.all(12),
                          child: Text('No candidate recordings found.',
                              style: TextStyle(color: Colors.grey)),
                        ),
                      )
                    else
                      Card(
                        child: Column(
                          children: [
                            for (var i = 0; i < candidates.length; i++)
                              _candidateTile(item, i, candidates[i], setSheetState),
                          ],
                        ),
                      ),
                    const SizedBox(height: 16),
                    const Text(
                      'Changes vs Existing Tags',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: changes.isEmpty
                            ? const Text(
                                'No tag changes needed (already matches or empty existing).',
                                style: TextStyle(color: Colors.grey),
                              )
                            : LayoutBuilder(
                                builder: (context, constraints) {
                                  final stackDiff = constraints.maxWidth < 340;
                                  return Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: changes.entries.map((e) {
                                      final change = e.value is Map
                                          ? Map<String, dynamic>.from(e.value as Map)
                                          : const <String, dynamic>{};
                                      final diffText =
                                          '${change["old"] ?? "—"}  ➔  ${change["new"] ?? "—"}';
                                      return Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 4),
                                        child: stackDiff
                                            ? Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    e.key,
                                                    style: const TextStyle(
                                                      fontWeight: FontWeight.bold,
                                                      color: Colors.blueAccent,
                                                    ),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(diffText),
                                                ],
                                              )
                                            : Row(
                                                children: [
                                                  SizedBox(
                                                    width: 105,
                                                    child: Text(
                                                      e.key,
                                                      style: const TextStyle(
                                                        fontWeight: FontWeight.bold,
                                                        color: Colors.blueAccent,
                                                      ),
                                                    ),
                                                  ),
                                                  Expanded(child: Text(diffText)),
                                                ],
                                              ),
                                      );
                                    }).toList(),
                                  );
                                },
                              ),
                      ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _candidateTile(
    BulkMatchItem item,
    int index,
    Map<String, dynamic> c,
    StateSetter setSheetState,
  ) {
    final coverUrl = c['cover_url']?.toString();
    final score = (c['score'] as num?)?.toStringAsFixed(2) ?? '';
    final durMs = c['duration_ms'] as int?;
    final dur = durMs == null
        ? ''
        : '${(durMs / 60000).floor()}:${((durMs / 1000) % 60).floor().toString().padLeft(2, '0')}';
    final selected = index == item.selectedCandidateIndex;
    final subtitle = [
      c['artist']?.toString() ?? '',
      c['release_title']?.toString() ?? '',
    ].where((s) => s.isNotEmpty).join('  •  ');

    return ListTile(
      selected: selected,
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          width: 44,
          height: 44,
          child: coverUrl == null || coverUrl.isEmpty
              ? const Icon(Icons.music_note)
              : Image.network(
                  coverUrl,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const Icon(Icons.music_note),
                ),
        ),
      ),
      title: Text(c['title']?.toString() ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [subtitle, if (dur.isNotEmpty) dur, if (score.isNotEmpty) 'match $score']
            .where((s) => s.isNotEmpty)
            .join('  •  '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: selected ? const Icon(Icons.check_circle, color: Colors.green) : null,
      onTap: _isApplying
          ? null
          : () {
              setState(() => item.selectCandidate(index));
              setSheetState(() {});
            },
    );
  }

  Future<void> _applyEligible() async {
    final targets = _items.where((item) => item.isEligibleForApply(_threshold)).toList();
    if (targets.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Apply Metadata Tags'),
        content: Text(
          'Apply tags to ${targets.length} file(s) matching "${_threshold.label}"?\n\n'
          'Cover art: ${_noCover ? "Skipped" : "Download & embed when available"}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text('Apply (${targets.length})'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    await _runApplyBatch(targets, checkAlternateCovers: true);
  }

  Future<void> _runApplyBatch(
    List<BulkMatchItem> targets, {
    bool checkAlternateCovers = true,
  }) async {
    setState(() {
      _isApplying = true;
      _cancelApplyRequested = false;
      _applyTotal = targets.length;
      _applyDone = 0;
    });

    var successCount = 0;
    var failCount = 0;
    var coverWarnCount = 0;
    final altCoverItems = <BulkMatchItem>[];

    await _runWorkerPool<BulkMatchItem>(
      targets,
      _applyConcurrency,
      (item) async {
        if (_cancelApplyRequested || !mounted) return;
        setState(() {
          _currentFileLabel = item.relpath;
        });

        final outcome = await _applySingleItem(
          item,
          checkAlternateCovers: checkAlternateCovers,
        );
        if (!mounted) return;

        setState(() {
          _applyDone++;
        });
        if (outcome.success) {
          successCount++;
          if (outcome.hasCoverWarn) coverWarnCount++;
          if (outcome.altCoverItem != null) {
            altCoverItems.add(outcome.altCoverItem!);
          }
        } else {
          failCount++;
        }
      },
      () => _cancelApplyRequested,
    );

    if (!mounted) return;
    setState(() {
      _isApplying = false;
      _currentFileLabel = '';
    });

    final parts = <String>[
      'Applied $successCount file(s)',
      if (failCount > 0) '$failCount failed',
      if (coverWarnCount > 0) '$coverWarnCount missing cover art',
      if (_cancelApplyRequested) 'stopped early',
    ];
    showAppSnackBar(context, parts.join(', '));

    if (altCoverItems.isNotEmpty && !_cancelApplyRequested && mounted) {
      await _promptAlternateCoverChoices(altCoverItems);
    }
  }

  Future<void> _promptAlternateCoverChoices(List<BulkMatchItem> altCoverItems) async {
    final autoApply = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Cover Art Available in Alternate Choices'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${altCoverItems.length} file(s) had their tags applied, but the selected choice '
                  'had no cover art. Another match choice for each file does have cover art available:',
                ),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: altCoverItems.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = altCoverItems[index];
                      final altIdx = item.alternateCoverCandidateIndex!;
                      final alt = item.candidates[altIdx];
                      final altLabel = [
                        '${alt['artist'] ?? ''} — ${alt['title'] ?? ''}',
                        if ((alt['release_title'] ?? '').toString().isNotEmpty)
                          alt['release_title'].toString(),
                      ].join(' • ');
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(item.relpath, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          'Alternate #${altIdx + 1}: $altLabel',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Would you like to automatically switch to those choices and re-apply tags & cover art, '
                  'or choose manually instead?',
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Choose Manually'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(dialogContext, true),
            icon: const Icon(Icons.auto_fix_high),
            label: Text('Yes, Auto-Apply (${altCoverItems.length})'),
          ),
        ],
      ),
    );

    if (!mounted) return;
    if (autoApply == true) {
      setState(() {
        for (final item in altCoverItems) {
          final altIdx = item.alternateCoverCandidateIndex;
          if (altIdx != null) {
            item.selectCandidate(altIdx);
          }
        }
      });
      await _runApplyBatch(altCoverItems, checkAlternateCovers: false);
    } else {
      showAppSnackBar(
        context,
        'Tap any file to pick another choice, then press Apply again.',
      );
    }
  }

  int _countForFilter(String filter) {
    final searchMatches = _searchQuery.trim().isEmpty
        ? _items
        : _items.where((i) => i.matchesSearch(_searchQuery));
    if (filter == 'all') return searchMatches.length;
    return searchMatches.where((i) => i.matchesFilter(filter)).length;
  }

  List<BulkMatchItem> get _filteredItems {
    return _items.where((i) {
      if (!i.matchesSearch(_searchQuery)) return false;
      if (_confidenceFilter == 'all') return true;
      return i.matchesFilter(_confidenceFilter);
    }).toList();
  }

  static const double _narrowBreakpoint = 380;

  Widget _confidenceChip(BulkMatchItem item) {
    if (item.applied) {
      return Chip(
        label: const Text('APPLIED', style: TextStyle(fontSize: 11)),
        backgroundColor: Colors.teal.shade800,
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 4),
      );
    }
    if (item.ignored) {
      return Chip(
        label: const Text('IGNORED', style: TextStyle(fontSize: 11)),
        backgroundColor: Colors.grey.shade800,
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 4),
      );
    }
    if (item.errorMessage != null || item.applyError != null) {
      return Chip(
        label: const Text('ERROR', style: TextStyle(fontSize: 11)),
        backgroundColor: Colors.red.shade900,
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 4),
      );
    }
    final conf = item.confidence;
    final Color bg;
    switch (conf) {
      case 'high':
        bg = Colors.green.shade800;
        break;
      case 'medium':
        bg = Colors.amber.shade800;
        break;
      case 'low':
        bg = Colors.deepOrange.shade800;
        break;
      default:
        bg = Colors.grey.shade800;
    }
    return Chip(
      label: Text(conf.toUpperCase(), style: const TextStyle(fontSize: 11)),
      backgroundColor: bg,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 4),
    );
  }

  List<Widget> _buildItemActionButtons(
    BulkMatchItem item, {
    required bool isNarrow,
    required int candCount,
    required bool hasError,
  }) {
    final density = isNarrow ? VisualDensity.compact : null;
    return [
      ListenableBuilder(
        listenable: AudioPreviewPlayer.instance,
        builder: (context, _) {
          final playing = AudioPreviewPlayer.instance.isPlayingPath(item.path);
          return IconButton(
            visualDensity: density,
            icon: Icon(
              playing ? Icons.pause_circle_outline : Icons.play_circle_outline,
            ),
            tooltip: playing ? 'Pause' : 'Play preview',
            onPressed: () =>
                AudioPreviewPlayer.instance.playOrToggle(item.path, label: item.relpath),
          );
        },
      ),
      if (!_isSelectionMode) ...[
        if (hasError && !item.ignored)
          IconButton(
            visualDensity: density,
            icon: item.isRetrying
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
            tooltip: 'Retry this file',
            onPressed: (_isMatching || _isApplying || item.isRetrying)
                ? null
                : () => _retrySingleItem(item),
          ),
        if (candCount > 1 || item.hasMatch || item.needsRepair)
          IconButton(
            visualDensity: density,
            icon: Badge(
              isLabelVisible: candCount > 1,
              label: Text('$candCount'),
              child: const Icon(Icons.tune),
            ),
            tooltip: 'Review & change choice',
            onPressed: () => _showCandidateReviewSheet(item),
          ),
        IconButton(
          visualDensity: density,
          icon: Icon(
            item.ignored ? Icons.visibility : Icons.visibility_off_outlined,
          ),
          tooltip: item.ignored ? 'Un-ignore file' : 'Ignore file',
          onPressed: _isApplying ? null : () => _toggleIgnore(item),
        ),
      ],
    ];
  }

  void _handleClose() {
    _cancelMatchRequested = true;
    _cancelApplyRequested = true;
    Navigator.pop(context, _appliedPaths.toList());
  }

  @override
  Widget build(BuildContext context) {
    final visible = _filteredItems;
    final hasActiveFilters =
        _searchQuery.trim().isNotEmpty || _confidenceFilter != 'all';
    final visiblePaths = visible.map((i) => i.path).toList();
    final allVisibleSelected =
        visiblePaths.isNotEmpty && visiblePaths.every(_selectedPaths.contains);
    final eligibleVisible = visible
        .where((i) => i.hasMatch && !i.ignored && !i.applied)
        .toList();
    final allEligibleVisibleIncluded = eligibleVisible.isNotEmpty &&
        eligibleVisible.every((i) => i.included);
    final selectedItems =
        _items.where((i) => _selectedPaths.contains(i.path)).toList();
    final eligibleCount = _items.where((i) => i.isEligibleForApply(_threshold)).length;
    final errorCount = _items
        .where((i) => !i.ignored && (i.errorMessage != null || i.applyError != null))
        .length;
    final isNarrowScreen = MediaQuery.sizeOf(context).width < _narrowBreakpoint;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleClose();
        }
      },
      child: Scaffold(
        appBar: _isSelectionMode
            ? AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Cancel selection',
                  onPressed: () => setState(() {
                    _isSelectionMode = false;
                    _selectedPaths.clear();
                  }),
                ),
                title: Text('${_selectedPaths.length} selected'),
                actions: [
                  if (isNarrowScreen)
                    IconButton(
                      onPressed: visiblePaths.isEmpty
                          ? null
                          : () {
                              setState(() {
                                if (allVisibleSelected) {
                                  _selectedPaths.removeAll(visiblePaths);
                                } else {
                                  _selectedPaths.addAll(visiblePaths);
                                }
                              });
                            },
                      icon: Icon(
                          allVisibleSelected ? Icons.deselect : Icons.select_all),
                      tooltip: allVisibleSelected ? 'Clear' : 'Select All',
                    )
                  else
                    TextButton.icon(
                      onPressed: visiblePaths.isEmpty
                          ? null
                          : () {
                              setState(() {
                                if (allVisibleSelected) {
                                  _selectedPaths.removeAll(visiblePaths);
                                } else {
                                  _selectedPaths.addAll(visiblePaths);
                                }
                              });
                            },
                      icon: Icon(
                          allVisibleSelected ? Icons.deselect : Icons.select_all),
                      label: Text(allVisibleSelected ? 'Clear' : 'Select All'),
                    ),
                ],
              )
            : AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back),
                  onPressed: _handleClose,
                ),
                title: const Text('Bulk Match & Review'),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.checklist),
                    tooltip: 'Select items for bulk ignore or include/exclude',
                    onPressed: visible.isEmpty || _isApplying
                        ? null
                        : () => setState(() => _isSelectionMode = true),
                  ),
                  if (errorCount > 0 && !_isMatching && !_isApplying)
                    isNarrowScreen
                        ? IconButton(
                            onPressed: _retryAllErrors,
                            tooltip: 'Retry Errors ($errorCount)',
                            icon: Badge.count(
                              count: errorCount,
                              child: const Icon(Icons.refresh),
                            ),
                          )
                        : TextButton.icon(
                            onPressed: _retryAllErrors,
                            icon: const Icon(Icons.refresh),
                            label: Text('Retry Errors ($errorCount)'),
                          ),
                ],
              ),
        body: LayoutBuilder(
          builder: (context, constraints) {
            final isNarrow = constraints.maxWidth < _narrowBreakpoint;
            return Column(
              children: [
                if (_isMatching || _isApplying)
                  Container(
                    width: double.infinity,
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _isApplying
                                    ? 'Applying $_applyDone / $_applyTotal...'
                                    : _matchTotal == 0
                                        ? _phaseMessage
                                        : 'Matching $_matchDone / $_matchTotal...',
                                style: const TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: () {
                                setState(() {
                                  if (_isApplying) {
                                    _cancelApplyRequested = true;
                                  } else {
                                    _cancelMatchRequested = true;
                                  }
                                });
                              },
                              icon: const Icon(Icons.stop, size: 18),
                              label: const Text('Stop'),
                            ),
                          ],
                        ),
                        if (_currentFileLabel.isNotEmpty)
                          Text(
                            _currentFileLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12, color: Colors.grey),
                          ),
                        const SizedBox(height: 6),
                        LinearProgressIndicator(
                          value: _isApplying
                              ? (_applyTotal > 0 ? _applyDone / _applyTotal : null)
                              : (_matchTotal > 0 ? _matchDone / _matchTotal : null),
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child: CustomScrollView(
                    slivers: [
                      SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (!_isMatching && !_isApplying)
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                child: Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  alignment: WrapAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      _phaseMessage,
                                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                                    ),
                                    if (errorCount > 0)
                                      TextButton.icon(
                                        onPressed: _retryAllErrors,
                                        icon: const Icon(Icons.refresh, size: 16),
                                        label: Text('Retry All Errors ($errorCount)'),
                                      ),
                                  ],
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 2, 12, 2),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: () => setState(() => _filtersExpanded = !_filtersExpanded),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                                  child: Row(
                                    children: [
                                      Icon(
                                        Icons.tune,
                                        size: 18,
                                        color: hasActiveFilters
                                            ? Theme.of(context).colorScheme.primary
                                            : Colors.grey,
                                      ),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: Text(
                                          'Search & Filters',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontWeight: FontWeight.w500,
                                            color: hasActiveFilters
                                                ? Theme.of(context).colorScheme.primary
                                                : null,
                                          ),
                                        ),
                                      ),
                                      if (hasActiveFilters) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          width: 7,
                                          height: 7,
                                          decoration: BoxDecoration(
                                            color: Theme.of(context).colorScheme.primary,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                      ],
                                      const SizedBox(width: 2),
                                      Icon(
                                        _filtersExpanded ? Icons.expand_less : Icons.expand_more,
                                        size: 20,
                                      ),
                                      const Spacer(),
                                      Text(
                                        '${visible.length} shown',
                                        style: const TextStyle(color: Colors.grey, fontSize: 13),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            AnimatedSize(
                              duration: const Duration(milliseconds: 180),
                              curve: Curves.easeInOut,
                              alignment: Alignment.topCenter,
                              child: _filtersExpanded
                                  ? Column(
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      children: [
                                        Padding(
                                          padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
                                          child: isNarrow
                                              ? Column(
                                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                                  children: [
                                                    TextField(
                                                      controller: _searchController,
                                                      decoration: InputDecoration(
                                                        hintText: 'Search filename, title, artist, album...',
                                                        prefixIcon: const Icon(Icons.search),
                                                        suffixIcon: _searchQuery.isEmpty
                                                            ? null
                                                            : IconButton(
                                                                icon: const Icon(Icons.clear),
                                                                tooltip: 'Clear search',
                                                                onPressed: () {
                                                                  _searchController.clear();
                                                                  setState(() => _searchQuery = '');
                                                                },
                                                              ),
                                                        isDense: true,
                                                        border: const OutlineInputBorder(),
                                                      ),
                                                      onChanged: (val) => setState(() => _searchQuery = val),
                                                    ),
                                                    if (!_isSelectionMode && eligibleVisible.isNotEmpty)
                                                      Align(
                                                        alignment: Alignment.centerRight,
                                                        child: TextButton.icon(
                                                          onPressed: _isApplying
                                                              ? null
                                                              : () {
                                                                  setState(() {
                                                                    final targetValue = !allEligibleVisibleIncluded;
                                                                    for (final item in eligibleVisible) {
                                                                      item.included = targetValue;
                                                                    }
                                                                  });
                                                                },
                                                          icon: Icon(
                                                            allEligibleVisibleIncluded
                                                                ? Icons.check_box_outline_blank
                                                                : Icons.check_box,
                                                            size: 18,
                                                          ),
                                                          label: Text(
                                                            allEligibleVisibleIncluded ? 'Deselect' : 'Select All',
                                                          ),
                                                        ),
                                                      ),
                                                  ],
                                                )
                                              : Row(
                                                  children: [
                                                    Expanded(
                                                      child: TextField(
                                                        controller: _searchController,
                                                        decoration: InputDecoration(
                                                          hintText: 'Search filename, title, artist, album...',
                                                          prefixIcon: const Icon(Icons.search),
                                                          suffixIcon: _searchQuery.isEmpty
                                                              ? null
                                                              : IconButton(
                                                                  icon: const Icon(Icons.clear),
                                                                  tooltip: 'Clear search',
                                                                  onPressed: () {
                                                                    _searchController.clear();
                                                                    setState(() => _searchQuery = '');
                                                                  },
                                                                ),
                                                          isDense: true,
                                                          border: const OutlineInputBorder(),
                                                        ),
                                                        onChanged: (val) => setState(() => _searchQuery = val),
                                                      ),
                                                    ),
                                                    if (!_isSelectionMode && eligibleVisible.isNotEmpty) ...[
                                                      const SizedBox(width: 8),
                                                      TextButton.icon(
                                                        onPressed: _isApplying
                                                            ? null
                                                            : () {
                                                                setState(() {
                                                                  final targetValue = !allEligibleVisibleIncluded;
                                                                  for (final item in eligibleVisible) {
                                                                    item.included = targetValue;
                                                                  }
                                                                });
                                                              },
                                                        icon: Icon(
                                                          allEligibleVisibleIncluded
                                                              ? Icons.check_box_outline_blank
                                                              : Icons.check_box,
                                                          size: 18,
                                                        ),
                                                        label: Text(
                                                          allEligibleVisibleIncluded ? 'Deselect' : 'Select All',
                                                        ),
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                        ),
                                        SingleChildScrollView(
                                          scrollDirection: Axis.horizontal,
                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                          child: Row(
                                            children: [
                                              for (final entry in const [
                                                ('all', 'All'),
                                                ('high', 'High'),
                                                ('medium', 'Medium'),
                                                ('low', 'Low'),
                                                ('none', 'None/Err'),
                                                ('no_cover', 'No Cover'),
                                              ])
                                                Padding(
                                                  padding: const EdgeInsets.only(right: 8),
                                                  child: FilterChip(
                                                    label: Text('${entry.$2} (${_countForFilter(entry.$1)})'),
                                                    selected: _confidenceFilter == entry.$1,
                                                    onSelected: (_) => setState(() => _confidenceFilter = entry.$1),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    )
                                  : const SizedBox.shrink(),
                            ),
                            const Divider(height: 1),
                          ],
                        ),
                      ),
                      if (visible.isEmpty)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text(
                                _isMatching ? 'Waiting for first result...' : 'No items in this filter.',
                                style: const TextStyle(color: Colors.grey),
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        )
                      else
                        SliverList.separated(
                          itemCount: visible.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final item = visible[index];
                            final cand = item.selectedCandidate;
                            final changeCount = item.selectedChanges.length;
                            final candCount = item.candidates.length;
                            final hasError = item.errorMessage != null || item.applyError != null;
                            final summary = item.errorMessage != null
                                ? item.errorMessage!
                                : cand == null
                                    ? 'No match found'
                                    : [
                                        '${cand['artist'] ?? ''} — ${cand['title'] ?? ''}',
                                        if ((cand['release_title'] ?? '').toString().isNotEmpty)
                                          cand['release_title'].toString(),
                                        changeCount > 0
                                            ? '$changeCount tag change(s)'
                                            : 'Matches existing tags',
                                      ].join(' • ');

                            final isSelected = _selectedPaths.contains(item.path);
                            final leadingCheckbox = _isSelectionMode
                                ? Checkbox(
                                    value: isSelected,
                                    onChanged: _isApplying
                                        ? null
                                        : (val) {
                                            setState(() {
                                              if (val == true) {
                                                _selectedPaths.add(item.path);
                                              } else {
                                                _selectedPaths.remove(item.path);
                                              }
                                            });
                                          },
                                  )
                                : Checkbox(
                                    value: item.included && !item.ignored && item.hasMatch,
                                    onChanged: (!item.hasMatch || item.ignored || item.applied || _isApplying)
                                        ? null
                                        : (val) => setState(() => item.included = val ?? false),
                                  );

                            final onLongPress = _isSelectionMode || _isApplying
                                ? null
                                : () => setState(() {
                                      _isSelectionMode = true;
                                      _selectedPaths.add(item.path);
                                    });
                            final onTap = _isSelectionMode
                                ? () => setState(() {
                                      if (isSelected) {
                                        _selectedPaths.remove(item.path);
                                      } else {
                                        _selectedPaths.add(item.path);
                                      }
                                    })
                                : () => _showCandidateReviewSheet(item);

                            if (isNarrow) {
                              final enabled = !item.ignored || _isSelectionMode;
                              final theme = Theme.of(context);
                              return Material(
                                color: _isSelectionMode && isSelected
                                    ? theme.colorScheme.primaryContainer.withValues(alpha: 0.25)
                                    : Colors.transparent,
                                child: InkWell(
                                  onTap: enabled ? onTap : null,
                                  onLongPress: enabled ? onLongPress : null,
                                  child: Opacity(
                                    opacity: enabled ? 1.0 : 0.5,
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(4, 8, 8, 4),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.stretch,
                                        children: [
                                          Row(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              leadingCheckbox,
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  children: [
                                                    Row(
                                                      children: [
                                                        Expanded(
                                                          child: Text(
                                                            item.relpath,
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: theme.textTheme.bodyLarge,
                                                          ),
                                                        ),
                                                        const SizedBox(width: 6),
                                                        _confidenceChip(item),
                                                      ],
                                                    ),
                                                    const SizedBox(height: 2),
                                                    Text(
                                                      summary,
                                                      maxLines: 2,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: theme.textTheme.bodyMedium?.copyWith(
                                                        color: item.errorMessage != null
                                                            ? Colors.redAccent
                                                            : theme.colorScheme.onSurfaceVariant,
                                                      ),
                                                    ),
                                                    if (item.applyError != null)
                                                      Text(
                                                        'Apply error: ${item.applyError}',
                                                        style: const TextStyle(
                                                          color: Colors.redAccent,
                                                          fontSize: 12,
                                                        ),
                                                      ),
                                                    if (item.coverWarning != null)
                                                      Text(
                                                        item.alternateCoverCandidateIndex != null
                                                            ? 'No cover on chosen release — alternate #${item.alternateCoverCandidateIndex! + 1} has cover art'
                                                            : 'Cover art skipped: ${item.coverWarning}',
                                                        style: const TextStyle(
                                                          color: Colors.amber,
                                                          fontSize: 12,
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                          Row(
                                            mainAxisAlignment: MainAxisAlignment.end,
                                            children: _buildItemActionButtons(
                                              item,
                                              isNarrow: true,
                                              candCount: candCount,
                                              hasError: hasError,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }

                            return ListTile(
                              enabled: !item.ignored || _isSelectionMode,
                              selected: _isSelectionMode && isSelected,
                              leading: leadingCheckbox,
                              title: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      item.relpath,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _confidenceChip(item),
                                ],
                              ),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    summary,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: item.errorMessage != null ? Colors.redAccent : null,
                                    ),
                                  ),
                                  if (item.applyError != null)
                                    Text(
                                      'Apply error: ${item.applyError}',
                                      style: const TextStyle(color: Colors.redAccent, fontSize: 12),
                                    ),
                                  if (item.coverWarning != null)
                                    Text(
                                      item.alternateCoverCandidateIndex != null
                                          ? 'No cover on chosen release — alternate #${item.alternateCoverCandidateIndex! + 1} has cover art'
                                          : 'Cover art skipped: ${item.coverWarning}',
                                      style: const TextStyle(color: Colors.amber, fontSize: 12),
                                    ),
                                ],
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: _buildItemActionButtons(
                                  item,
                                  isNarrow: false,
                                  candCount: candCount,
                                  hasError: hasError,
                                ),
                              ),
                              onLongPress: onLongPress,
                              onTap: onTap,
                            );
                          },
                        ),
                    ],
                  ),
                ),
                const AudioPreviewBar(),
                const Divider(height: 1),
                if (_isSelectionMode)
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                      child: Row(
                        children: [
                          Expanded(
                            child: FilledButton.tonalIcon(
                              onPressed: selectedItems.isEmpty || _isApplying
                                  ? null
                                  : () {
                                      final allIgnored =
                                          selectedItems.every((i) => i.ignored);
                                      _ignoreItemsBatch(selectedItems, !allIgnored);
                                    },
                              icon: Icon(
                                selectedItems.isNotEmpty &&
                                        selectedItems.every((i) => i.ignored)
                                    ? Icons.visibility
                                    : Icons.visibility_off_outlined,
                              ),
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  selectedItems.isNotEmpty &&
                                          selectedItems.every((i) => i.ignored)
                                      ? 'Un-ignore (${selectedItems.length})'
                                      : 'Ignore (${selectedItems.length})',
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton.tonalIcon(
                              onPressed: selectedItems.isEmpty || _isApplying
                                  ? null
                                  : () {
                                      final matchable = selectedItems
                                          .where((i) => i.hasMatch && !i.ignored && !i.applied)
                                          .toList();
                                      final allIncluded = matchable.isNotEmpty &&
                                          matchable.every((i) => i.included);
                                      setState(() {
                                        for (final item in matchable) {
                                          item.included = !allIncluded;
                                        }
                                        _selectedPaths.clear();
                                        _isSelectionMode = false;
                                      });
                                    },
                              icon: const Icon(Icons.playlist_add_check),
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  selectedItems
                                          .where((i) => i.hasMatch && !i.ignored && !i.applied)
                                          .isEmpty
                                      ? 'Include/Exclude'
                                      : (selectedItems
                                              .where((i) =>
                                                  i.hasMatch && !i.ignored && !i.applied)
                                              .every((i) => i.included)
                                          ? 'Exclude (${selectedItems.length})'
                                          : 'Include (${selectedItems.length})'),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                      child: isNarrow
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                DropdownButtonFormField<ApplyThreshold>(
                                  isExpanded: true,
                                  initialValue: _threshold,
                                  decoration: const InputDecoration(
                                    labelText: 'Apply confidence',
                                    isDense: true,
                                    border: OutlineInputBorder(),
                                  ),
                                  items: ApplyThreshold.values
                                      .map(
                                        (t) => DropdownMenuItem(
                                          value: t,
                                          child: Text(t.label, overflow: TextOverflow.ellipsis),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: _isApplying
                                      ? null
                                      : (val) {
                                          if (val != null) setState(() => _threshold = val);
                                        },
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    FilterChip(
                                      label: const Text('Skip Cover Art'),
                                      selected: _noCover,
                                      onSelected: _isApplying
                                          ? null
                                          : (val) => setState(() => _noCover = val),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: FilledButton.icon(
                                        onPressed: (_isMatching || _isApplying || eligibleCount == 0)
                                            ? null
                                            : _applyEligible,
                                        icon: const Icon(Icons.done_all),
                                        label: FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: Text(
                                            _isApplying
                                                ? 'Applying...'
                                                : 'Apply ($eligibleCount file${eligibleCount == 1 ? '' : 's'})',
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: DropdownButtonFormField<ApplyThreshold>(
                                        isExpanded: true,
                                        initialValue: _threshold,
                                        decoration: const InputDecoration(
                                          labelText: 'Apply confidence',
                                          isDense: true,
                                          border: OutlineInputBorder(),
                                        ),
                                        items: ApplyThreshold.values
                                            .map(
                                              (t) => DropdownMenuItem(
                                                value: t,
                                                child: Text(t.label, overflow: TextOverflow.ellipsis),
                                              ),
                                            )
                                            .toList(),
                                        onChanged: _isApplying
                                            ? null
                                            : (val) {
                                                if (val != null) setState(() => _threshold = val);
                                              },
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    FilterChip(
                                      label: const Text('Skip Cover Art'),
                                      selected: _noCover,
                                      onSelected: _isApplying
                                          ? null
                                          : (val) => setState(() => _noCover = val),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                SizedBox(
                                  width: double.infinity,
                                  child: FilledButton.icon(
                                    onPressed: (_isMatching || _isApplying || eligibleCount == 0)
                                        ? null
                                        : _applyEligible,
                                    icon: const Icon(Icons.done_all),
                                    label: Text(
                                      _isApplying
                                          ? 'Applying...'
                                          : 'Apply ($eligibleCount file${eligibleCount == 1 ? '' : 's'})',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

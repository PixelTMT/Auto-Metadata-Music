import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../ffi/musicmeta_bridge.dart';
import '../models/bulk_match_item.dart';
import '../services/audio_preview_player.dart';
import '../services/cache_store.dart';
import '../services/ignored_files_store.dart';
import '../services/scan_cache_store.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/audio_preview_bar.dart';
import 'bulk_match_screen.dart';
import 'file_detail_screen.dart';

List<dynamic> filterAndSortScanFiles(
  List<dynamic> files, {
  required Set<String> ignoredFiles,
  required bool skipTagged,
  required String searchQuery,
  required String filterMode,
  required String sortBy,
}) {
  final q = searchQuery.trim().toLowerCase();
  final list = files.where((fileItem) {
    if (fileItem is! Map) return false;
    final item = Map<String, dynamic>.from(fileItem);
    final path = (item["path"] ?? "").toString();
    if (ignoredFiles.contains(path)) {
      return false;
    }

    final alreadyTagged = isFileAlreadyTagged(item);
    if (skipTagged && alreadyTagged) {
      return false;
    }

    final relpath = (item["relpath"] ?? "").toString().toLowerCase();
    final tags = item["tags"] is Map ? item["tags"] as Map : const {};
    final title = (tags["title"] ?? "").toString().toLowerCase();
    final artist = (tags["artist"] ?? "").toString().toLowerCase();

    if (q.isNotEmpty) {
      if (!relpath.contains(q) && !title.contains(q) && !artist.contains(q)) {
        return false;
      }
    }

    if (filterMode == "untagged") {
      if (title.trim().isNotEmpty || artist.trim().isNotEmpty) return false;
    } else if (filterMode == "tagged") {
      if ((title.trim().isEmpty && artist.trim().isEmpty) || alreadyTagged) {
        return false;
      }
    } else if (filterMode == "no_cover") {
      if (item["has_cover"] == true) return false;
    }
    return true;
  }).toList();

  list.sort((a, b) {
    if (sortBy == "title") {
      final ta = (a["tags"]?["title"] ?? "").toString();
      final tb = (b["tags"]?["title"] ?? "").toString();
      return ta.compareTo(tb);
    } else if (sortBy == "artist") {
      final aa = (a["tags"]?["artist"] ?? "").toString();
      final ab = (b["tags"]?["artist"] ?? "").toString();
      return aa.compareTo(ab);
    } else {
      final ra = (a["relpath"] ?? "").toString();
      final rb = (b["relpath"] ?? "").toString();
      return ra.compareTo(rb);
    }
  });

  return list;
}

class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key});

  @override
  State<ScanScreen> createState() => ScanScreenState();
}

class ScanScreenState extends State<ScanScreen> {
  static const _skipTaggedPrefKey = "skip_tagged";

  static String savedDir = "";
  static bool skipTagged = true;
  static List<dynamic> cachedFiles = [];
  static final Map<String, Future<Uint8List?>> _coverFutures = {};

  bool _isLoading = false;
  bool _isSyncing = false;
  String _statusMessage = "Select a music folder to begin scanning (local device scan only, zero network cost).";
  late MusicMetaBridge _bridge;

  String _searchQuery = "";
  String _filterMode = "all"; // all, untagged, tagged, no_cover
  String _sortBy = "path"; // path, title, artist
  bool _filtersExpanded = true;
  final TextEditingController _searchController = TextEditingController();
  Set<String> _ignoredFiles = {};
  bool _isSelectionMode = false;
  final Set<String> _selectedPaths = {};

  @override
  void initState() {
    super.initState();
    _bridge = MusicMetaBridge();
    _loadSavedDir();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadSavedDir() async {
    final prefs = await SharedPreferences.getInstance();
    final persistentDir = prefs.getString("saved_music_dir") ?? "";
    final savedSkipTagged = prefs.getBool(_skipTaggedPrefKey);
    final ignored = await IgnoredFilesStore.load();
    if (!mounted) return;
    setState(() {
      _ignoredFiles = ignored;
      if (savedSkipTagged != null) {
        skipTagged = savedSkipTagged;
      }
      if (persistentDir.isNotEmpty && savedDir.isEmpty) {
        savedDir = persistentDir;
      }
      if (cachedFiles.isNotEmpty) {
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      }
    });

    if (savedDir.isNotEmpty && cachedFiles.isEmpty) {
      final cachedScan = await ScanCacheStore.load(savedDir);
      if (!mounted) return;
      if (cachedScan != null) {
        setState(() {
          cachedFiles = cachedScan;
          _statusMessage = _scanStatusMessage(cachedFiles.length);
        });
        if (Platform.isAndroid && !await MusicMetaBridge.hasStoragePermission()) {
          if (!mounted) return;
          setState(() {
            _statusMessage =
                "${_scanStatusMessage(cachedFiles.length)} Grant storage access to sync folder changes.";
          });
          return;
        }
        _syncFolderIncremental(savedDir);
        return;
      }

      if (Platform.isAndroid && !await MusicMetaBridge.hasStoragePermission()) {
        if (!mounted) return;
        setState(() {
          _statusMessage =
              "Storage permission required to scan $savedDir. Tap Select Music Directory or Refresh to grant access.";
        });
        return;
      }
      _scanFolder(savedDir);
    }
  }

  String _scanStatusMessage(int total) {
    final ignoredInScan = cachedFiles.where((f) => _ignoredFiles.contains(f["path"])).length;
    if (ignoredInScan > 0) {
      return "Found $total audio file(s) ($ignoredInScan ignored).";
    }
    return "Found $total audio file(s) ready for review.";
  }

  Future<void> _ignoreFile(String path, String label) async {
    await _ignoreFiles([path], label: label);
  }

  Future<void> _ignoreFiles(Iterable<String> paths, {String? label}) async {
    final targetPaths = paths.where((p) => p.isNotEmpty).toList();
    if (targetPaths.isEmpty) return;
    final updated = await IgnoredFilesStore.addAll(targetPaths);
    if (!mounted) return;
    setState(() {
      _ignoredFiles = updated;
      _selectedPaths.removeAll(targetPaths);
      if (_selectedPaths.isEmpty) {
        _isSelectionMode = false;
      }
      if (cachedFiles.isNotEmpty) {
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      }
    });
    final summary = targetPaths.length == 1
        ? 'Ignored "${label ?? targetPaths.first.split(RegExp(r'[/\\]')).last}"'
        : 'Ignored ${targetPaths.length} file(s)';
    showAppSnackBar(
      context,
      summary,
      action: SnackBarAction(
        label: 'Undo',
        onPressed: () => _unignoreFiles(targetPaths),
      ),
    );
  }

  Future<void> _unignoreFile(String path) => _unignoreFiles([path]);

  Future<void> _unignoreFiles(Iterable<String> paths) async {
    final updated = await IgnoredFilesStore.removeAll(paths);
    if (!mounted) return;
    setState(() {
      _ignoredFiles = updated;
      if (cachedFiles.isNotEmpty) {
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      }
    });
  }

  Future<void> _clearIgnoredFiles() async {
    final updated = await IgnoredFilesStore.clear();
    if (!mounted) return;
    setState(() {
      _ignoredFiles = updated;
      if (cachedFiles.isNotEmpty) {
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      }
    });
  }

  Future<void> _showIgnoredFilesDialog() async {
    var dialogSearch = '';
    final selectedInDialog = <String>{};

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final sorted = _ignoredFiles.toList()..sort();
            final q = dialogSearch.trim().toLowerCase();
            final filteredIgnored = q.isEmpty
                ? sorted
                : sorted.where((p) => p.toLowerCase().contains(q)).toList();
            selectedInDialog.removeWhere((p) => !sorted.contains(p));
            final allVisibleSelected = filteredIgnored.isNotEmpty &&
                filteredIgnored.every(selectedInDialog.contains);

            return AlertDialog(
              title: Text('Ignored Files (${sorted.length})'),
              content: SizedBox(
                width: 480,
                height: 360,
                child: sorted.isEmpty
                    ? const Center(child: Text('No ignored files.'))
                    : Column(
                        children: [
                          TextField(
                            decoration: const InputDecoration(
                              hintText: 'Search ignored files...',
                              prefixIcon: Icon(Icons.search),
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                            onChanged: (val) =>
                                setDialogState(() => dialogSearch = val),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              TextButton.icon(
                                onPressed: filteredIgnored.isEmpty
                                    ? null
                                    : () {
                                        setDialogState(() {
                                          if (allVisibleSelected) {
                                            selectedInDialog
                                                .removeAll(filteredIgnored);
                                          } else {
                                            selectedInDialog
                                                .addAll(filteredIgnored);
                                          }
                                        });
                                      },
                                icon: Icon(
                                  allVisibleSelected
                                      ? Icons.deselect
                                      : Icons.select_all,
                                  size: 18,
                                ),
                                label: Text(
                                  allVisibleSelected
                                      ? 'Clear (${filteredIgnored.length})'
                                      : 'Select All (${filteredIgnored.length})',
                                ),
                              ),
                              if (selectedInDialog.isNotEmpty)
                                FilledButton.tonalIcon(
                                  onPressed: () async {
                                    final toRestore = selectedInDialog.toList();
                                    await _unignoreFiles(toRestore);
                                    selectedInDialog.clear();
                                    if (context.mounted) {
                                      setDialogState(() {});
                                    }
                                  },
                                  icon: const Icon(Icons.restore, size: 18),
                                  label: Text(
                                    'Un-ignore (${selectedInDialog.length})',
                                  ),
                                ),
                            ],
                          ),
                          const Divider(height: 1),
                          Expanded(
                            child: filteredIgnored.isEmpty
                                ? const Center(
                                    child: Text('No matching ignored files.'),
                                  )
                                : ListView.builder(
                                    itemCount: filteredIgnored.length,
                                    itemBuilder: (context, index) {
                                      final filePath = filteredIgnored[index];
                                      final name =
                                          filePath.split(RegExp(r'[/\\]')).last;
                                      final checked =
                                          selectedInDialog.contains(filePath);
                                      return ListTile(
                                        dense: true,
                                        visualDensity: VisualDensity.compact,
                                        contentPadding: EdgeInsets.zero,
                                        horizontalTitleGap: 8,
                                        leading: Checkbox(
                                          value: checked,
                                          onChanged: (val) {
                                            setDialogState(() {
                                              if (val == true) {
                                                selectedInDialog.add(filePath);
                                              } else {
                                                selectedInDialog
                                                    .remove(filePath);
                                              }
                                            });
                                          },
                                        ),
                                        title: Text(
                                          name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        subtitle: Text(
                                          filePath,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        onTap: () {
                                          setDialogState(() {
                                            if (checked) {
                                              selectedInDialog.remove(filePath);
                                            } else {
                                              selectedInDialog.add(filePath);
                                            }
                                          });
                                        },
                                        trailing: IconButton(
                                          icon: const Icon(Icons.restore),
                                          tooltip: 'Un-ignore',
                                          onPressed: () async {
                                            await _unignoreFile(filePath);
                                            selectedInDialog.remove(filePath);
                                            if (context.mounted) {
                                              setDialogState(() {});
                                            }
                                          },
                                        ),
                                      );
                                    },
                                  ),
                          ),
                        ],
                      ),
              ),
              actions: [
                if (sorted.isNotEmpty)
                  TextButton(
                    onPressed: () async {
                      await _clearIgnoredFiles();
                      selectedInDialog.clear();
                      if (context.mounted) {
                        setDialogState(() {});
                      }
                    },
                    child: const Text('Un-ignore All'),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<bool> _ensureAndroidStoragePermission() async {
    if (!Platform.isAndroid) return true;
    if (await MusicMetaBridge.hasStoragePermission()) return true;
    if (!mounted) return false;

    final grant = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Storage Access Required'),
        content: const Text(
          'MusicMeta needs storage access to scan audio folders and write metadata tags and cover art back to your files.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Grant Access'),
          ),
        ],
      ),
    );
    if (grant != true || !mounted) return false;

    final granted = await MusicMetaBridge.requestStoragePermission();
    if (!mounted) return false;
    if (!granted) {
      setState(() {
        _statusMessage =
            'Storage permission was not granted. Please allow All Files Access to scan your music folder.';
      });
      showAppSnackBar(
        context,
        'Storage access is required to read and tag local audio files.',
      );
    }
    return granted;
  }

  Future<void> _pickFolder() async {
    if (!await _ensureAndroidStoragePermission()) return;
    if (!mounted) return;

    String? selectedPath;
    if (Platform.isAndroid) {
      try {
        final uri = await FilePicker.pickDirectory();
        if (uri == null) return;
        selectedPath = await MusicMetaBridge.resolveAndroidDirectoryUri(uri);
        if (!mounted) return;
        if (selectedPath == null || selectedPath.isEmpty) {
          const msg =
              'Could not resolve this folder path. Please select a folder under Internal Storage or SD card (e.g. Music or Download).';
          setState(() {
            _statusMessage = msg;
          });
          showAppSnackBar(context, msg);
          return;
        }
      } on PlatformException catch (e) {
        if (!mounted) return;
        final msg = 'Folder picker error: ${e.message ?? e.code}';
        setState(() {
          _statusMessage = msg;
        });
        showAppSnackBar(context, msg);
        return;
      }
    } else {
      selectedPath = await FilePicker.getDirectoryPath();
    }

    if (selectedPath != null && selectedPath.isNotEmpty) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString("saved_music_dir", selectedPath);
      if (!mounted) return;
      setState(() {
        savedDir = selectedPath!;
      });
      _scanFolder(selectedPath);
    }
  }

  Future<Uint8List?> _coverFor(String path) {
    return _coverFutures.putIfAbsent(path, () async {
      final res = await _bridge.getCoverAsync(path);
      final data = res["data"];
      if (data == null) return null;
      return base64Decode(data.toString());
    });
  }

  Future<String> _resolveCachePath() => CacheStore.resolvePath();

  Widget _leadingFor(Map<String, dynamic> fileItem) {
    const icon = Icon(Icons.audio_file, color: Colors.deepPurpleAccent);
    if (fileItem["has_cover"] != true) return icon;
    return FutureBuilder<Uint8List?>(
      future: _coverFor(fileItem["path"] ?? ""),
      builder: (context, snap) {
        final bytes = snap.data;
        if (bytes == null) return icon;
        return ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Image.memory(bytes, width: 40, height: 40, fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => icon),
        );
      },
    );
  }

  Future<void> _scanFolder(String dir) async {
    _coverFutures.clear();
    setState(() {
      _isLoading = true;
      _isSyncing = false;
      _selectedPaths.clear();
      _isSelectionMode = false;
      _statusMessage = "Scanning local files...";
    });

    try {
      // Always index all files so toggling "Skip fully tagged" filters in memory without rescanning.
      final res = await _bridge.scanDirAsync(dir, false);
      if (!mounted) return;

      if (res.containsKey("error")) {
        setState(() {
          _isLoading = false;
          _statusMessage = "Error: ${res["error"]}";
          cachedFiles = [];
        });
        return;
      }

      final withStats = await ScanCacheStore.attachStats((res["files"] as List?) ?? const []);
      await ScanCacheStore.save(dir, withStats);
      if (!mounted) return;

      setState(() {
        _isLoading = false;
        cachedFiles = withStats;
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _statusMessage = "Error scanning folder: $e";
        cachedFiles = [];
      });
    }
  }

  Future<void> _syncFolderIncremental(String dir) async {
    if (_isSyncing || _isLoading) return;
    setState(() {
      _isSyncing = true;
      _statusMessage = "${_scanStatusMessage(cachedFiles.length)} Syncing changes...";
    });

    try {
      final result = await ScanCacheStore.syncDirectory(dir, cachedFiles);
      if (!mounted || savedDir != dir) return;

      if (result.hasChanges) {
        final newPaths = result.files.map((e) => (e["path"] ?? "").toString()).toSet();
        _coverFutures.removeWhere((p, _) => !newPaths.contains(p));
        await ScanCacheStore.save(dir, result.files);
        if (!mounted || savedDir != dir) return;

        setState(() {
          _isSyncing = false;
          cachedFiles = result.files;
          _selectedPaths.removeWhere((p) => !newPaths.contains(p));
          final parts = <String>[
            if (result.added > 0) '+${result.added} added',
            if (result.updated > 0) '${result.updated} updated',
            if (result.removed > 0) '${result.removed} removed',
          ];
          _statusMessage =
              "${_scanStatusMessage(cachedFiles.length)} (${parts.join(', ')})";
        });
      } else {
        setState(() {
          _isSyncing = false;
          _statusMessage = _scanStatusMessage(cachedFiles.length);
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isSyncing = false;
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      });
    }
  }

  Future<void> _rescanSavedFolder() async {
    if (savedDir.isEmpty) return;
    if (!await _ensureAndroidStoragePermission()) return;
    if (!mounted) return;
    _scanFolder(savedDir);
  }

  Future<void> _refreshFiles(Iterable<String> paths) async {
    var changed = false;
    for (final path in paths) {
      _coverFutures.remove(path);
      final updated = await _bridge.readFileAsync(path, savedDir);
      if (!mounted || updated.containsKey("error")) continue;
      final withStat = await ScanCacheStore.attachStat(updated);
      if (!mounted) return;
      final idx = cachedFiles.indexWhere((item) => item["path"] == path);
      if (idx != -1) {
        cachedFiles[idx] = withStat;
        changed = true;
      }
    }
    if (changed) {
      await ScanCacheStore.save(savedDir, cachedFiles);
      if (!mounted) return;
      setState(() {
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      });
    }
  }

  Future<void> _refreshFile(String path) => _refreshFiles([path]);

  Future<void> _openBulkMatch({List<Map<String, dynamic>>? preselectedFiles}) async {
    if (savedDir.isEmpty || _isLoading) return;

    final prefs = await SharedPreferences.getInstance();
    final appKey = prefs.getString("acoustid_app_key") ?? "";
    final userKey = prefs.getString("acoustid_user_key");
    final userAgent = prefs.getString("musicbrainz_user_agent");
    final cachePath = await _resolveCachePath();
    if (!mounted) return;

    List<Map<String, dynamic>> initialFiles;
    bool ignoreIgnoredFiles;
    bool ignoreAlreadyTagged;
    int? maxFiles;

    if (preselectedFiles != null) {
      if (preselectedFiles.isEmpty) return;
      initialFiles = preselectedFiles;
      ignoreIgnoredFiles = true;
      ignoreAlreadyTagged = false;
      maxFiles = null;
    } else {
      ignoreIgnoredFiles = true;
      ignoreAlreadyTagged = skipTagged;
      var limitToBatch = true;
      final batchSizeController = TextEditingController(text: '10');

      final start = await showDialog<bool>(
        context: context,
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (context, setDialogState) {
              final parsedLimit = int.tryParse(batchSizeController.text.trim());
              final isLimitValid =
                  !limitToBatch || (parsedLimit != null && parsedLimit > 0);
              final dialogMaxFiles = limitToBatch ? parsedLimit : null;
              final previewTargets = selectBulkTargetFiles(
                cachedFiles,
                ignoredFiles: _ignoredFiles,
                ignoreIgnoredFiles: ignoreIgnoredFiles,
                ignoreAlreadyTagged: ignoreAlreadyTagged,
              );
              final totalEligible = previewTargets.length;
              final matchedCount = (dialogMaxFiles != null &&
                      dialogMaxFiles > 0 &&
                      totalEligible > dialogMaxFiles)
                  ? dialogMaxFiles
                  : totalEligible;

              return AlertDialog(
                title: const Text('Bulk Match Options'),
                content: SizedBox(
                  width: 440,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: ignoreIgnoredFiles,
                          title: const Text('Ignore files in ignore list'),
                          subtitle: Text('${_ignoredFiles.length} ignored file(s)'),
                          onChanged: (val) =>
                              setDialogState(() => ignoreIgnoredFiles = val ?? true),
                        ),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: ignoreAlreadyTagged,
                          title: const Text('Ignore already tagged files (Title + Artist)'),
                          subtitle: const Text('Uses cached scan data (no rescan needed)'),
                          onChanged: (val) =>
                              setDialogState(() => ignoreAlreadyTagged = val ?? true),
                        ),
                        const SizedBox(height: 8),
                        SegmentedButton<bool>(
                          style: SegmentedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          segments: const [
                            ButtonSegment<bool>(
                              value: true,
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text('Match first N'),
                              ),
                            ),
                            ButtonSegment<bool>(
                              value: false,
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text('Match all'),
                              ),
                            ),
                          ],
                          selected: {limitToBatch},
                          onSelectionChanged: (selection) =>
                              setDialogState(() => limitToBatch = selection.first),
                        ),
                        if (limitToBatch) ...[
                          const SizedBox(height: 10),
                          TextField(
                            controller: batchSizeController,
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                            decoration: InputDecoration(
                              labelText: 'Number of files to match first',
                              isDense: true,
                              border: const OutlineInputBorder(),
                              errorText: isLimitValid
                                  ? null
                                  : 'Enter a number greater than 0',
                            ),
                            onChanged: (_) => setDialogState(() {}),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Text(
                          !isLimitValid
                              ? 'Enter how many files to match first.'
                              : (limitToBatch
                                  ? '$matchedCount of $totalEligible file(s) will be matched (cached results reused).'
                                  : '$totalEligible file(s) will be matched (cached results reused).'),
                          style: const TextStyle(fontSize: 13, color: Colors.grey),
                        ),
                        if (appKey.trim().isEmpty) ...[
                          const SizedBox(height: 10),
                          const Text(
                            'Warning: AcoustID App Key is not set in Settings.',
                            style: TextStyle(fontSize: 13, color: Colors.amber),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: const Text('Cancel'),
                  ),
                  FilledButton.icon(
                    onPressed: (!isLimitValid || previewTargets.isEmpty)
                        ? null
                        : () => Navigator.pop(dialogContext, true),
                    icon: const Icon(Icons.auto_fix_high),
                    label: const Text('Start Matching'),
                  ),
                ],
              );
            },
          );
        },
      );

      maxFiles = limitToBatch
          ? int.tryParse(batchSizeController.text.trim())
          : null;
      batchSizeController.dispose();

      if (start != true || !mounted) return;
      if (limitToBatch && (maxFiles == null || maxFiles <= 0)) return;

      initialFiles = selectBulkTargetFiles(
        cachedFiles,
        ignoredFiles: _ignoredFiles,
        ignoreIgnoredFiles: ignoreIgnoredFiles,
        ignoreAlreadyTagged: ignoreAlreadyTagged,
        maxFiles: maxFiles,
      );
    }

    final appliedPaths = await Navigator.push<List<String>>(
      context,
      MaterialPageRoute(
        builder: (context) => BulkMatchScreen(
          rootPath: savedDir,
          cachePath: cachePath,
          appKey: appKey,
          userKey: userKey,
          userAgent: userAgent,
          initialFiles: initialFiles,
          initialIgnoredPaths: _ignoredFiles,
          needsFullRescan: false,
          ignoreIgnoredFiles: ignoreIgnoredFiles,
          ignoreAlreadyTagged: ignoreAlreadyTagged,
          maxFiles: maxFiles,
        ),
      ),
    );

    final updatedIgnored = await IgnoredFilesStore.load();
    if (!mounted) return;
    setState(() {
      _ignoredFiles = updatedIgnored;
      _selectedPaths.clear();
      _isSelectionMode = false;
      if (cachedFiles.isNotEmpty) {
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      }
    });

    if (appliedPaths != null && appliedPaths.isNotEmpty) {
      await _refreshFiles(appliedPaths);
    }
  }

  List<dynamic> get _filteredFiles {
    return filterAndSortScanFiles(
      cachedFiles,
      ignoredFiles: _ignoredFiles,
      skipTagged: skipTagged,
      searchQuery: _searchQuery,
      filterMode: _filterMode,
      sortBy: _sortBy,
    );
  }

  void _toggleSelection(String path) {
    setState(() {
      if (_selectedPaths.contains(path)) {
        _selectedPaths.remove(path);
      } else {
        _selectedPaths.add(path);
      }
    });
  }

  void _enterSelectionMode([String? initialPath]) {
    setState(() {
      _isSelectionMode = true;
      if (initialPath != null) {
        _selectedPaths.add(initialPath);
      }
    });
  }

  void _exitSelectionMode() {
    setState(() {
      _isSelectionMode = false;
      _selectedPaths.clear();
    });
  }

  static const double _narrowBreakpoint = 380;

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredFiles;
    final hasActiveFilters =
        _searchQuery.trim().isNotEmpty || _filterMode != 'all' || _sortBy != 'path';
    final filteredPaths = filtered.map((f) => (f["path"] ?? "").toString()).where((p) => p.isNotEmpty).toList();
    final allVisibleSelected = filteredPaths.isNotEmpty && filteredPaths.every(_selectedPaths.contains);
    final isNarrowScreen = MediaQuery.sizeOf(context).width < _narrowBreakpoint;

    return Scaffold(
      appBar: _isSelectionMode
          ? AppBar(
              leading: IconButton(
                icon: const Icon(Icons.close),
                tooltip: 'Cancel selection',
                onPressed: _exitSelectionMode,
              ),
              title: Text('${_selectedPaths.length} selected'),
              actions: [
                if (isNarrowScreen)
                  IconButton(
                    onPressed: filteredPaths.isEmpty
                        ? null
                        : () {
                            setState(() {
                              if (allVisibleSelected) {
                                _selectedPaths.removeAll(filteredPaths);
                              } else {
                                _selectedPaths.addAll(filteredPaths);
                              }
                            });
                          },
                    icon: Icon(allVisibleSelected ? Icons.deselect : Icons.select_all),
                    tooltip: allVisibleSelected ? 'Clear' : 'Select All',
                  )
                else
                  TextButton.icon(
                    onPressed: filteredPaths.isEmpty
                        ? null
                        : () {
                            setState(() {
                              if (allVisibleSelected) {
                                _selectedPaths.removeAll(filteredPaths);
                              } else {
                                _selectedPaths.addAll(filteredPaths);
                              }
                            });
                          },
                    icon: Icon(allVisibleSelected ? Icons.deselect : Icons.select_all),
                    label: Text(allVisibleSelected ? 'Clear' : 'Select All'),
                  ),
              ],
            )
          : AppBar(
              title: const Text('Local Music Scanner'),
              actions: [
                IconButton(
                  icon: const Icon(Icons.checklist),
                  tooltip: 'Select files for ignore or bulk match',
                  onPressed: filtered.isEmpty ? null : () => _enterSelectionMode(),
                ),
                IconButton(
                  icon: _ignoredFiles.isEmpty
                      ? const Icon(Icons.visibility_off_outlined)
                      : Badge.count(
                          count: _ignoredFiles.length,
                          child: const Icon(Icons.visibility_off_outlined),
                        ),
                  onPressed: _showIgnoredFilesDialog,
                  tooltip: 'Ignored Files',
                ),
                IconButton(
                  icon: const Icon(Icons.refresh),
                  onPressed: savedDir.isNotEmpty ? _rescanSavedFolder : null,
                  tooltip: 'Rescan Folder',
                )
              ],
            ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrow = constraints.maxWidth < _narrowBreakpoint;
          return Column(
            children: [
              if (_isSyncing) const LinearProgressIndicator(minHeight: 2),
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (isNarrow) ...[
                                  ElevatedButton.icon(
                                    onPressed: _pickFolder,
                                    icon: const Icon(Icons.folder_open),
                                    label: Text(
                                      savedDir.isEmpty ? 'Select Music Directory' : 'Folder: $savedDir',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  FilledButton.tonalIcon(
                                    onPressed: (savedDir.isEmpty || _isLoading) ? null : _openBulkMatch,
                                    icon: const Icon(Icons.auto_fix_high),
                                    label: const Text('Bulk Match'),
                                  ),
                                ] else
                                  Row(
                                    children: [
                                      Expanded(
                                        child: ElevatedButton.icon(
                                          onPressed: _pickFolder,
                                          icon: const Icon(Icons.folder_open),
                                          label: Text(
                                            savedDir.isEmpty ? 'Select Music Directory' : 'Folder: $savedDir',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      FilledButton.tonalIcon(
                                        onPressed: (savedDir.isEmpty || _isLoading) ? null : _openBulkMatch,
                                        icon: const Icon(Icons.auto_fix_high),
                                        label: const Text('Bulk Match'),
                                      ),
                                    ],
                                  ),
                                const SizedBox(height: 6),
                                InkWell(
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
                                            'Filters & Sort',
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
                                          '${filtered.length} shown',
                                          style: const TextStyle(color: Colors.grey, fontSize: 13),
                                        ),
                                      ],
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
                                            Row(
                                              children: [
                                                Checkbox(
                                                  value: skipTagged,
                                                  onChanged: (val) async {
                                                    final next = val ?? true;
                                                    setState(() {
                                                      skipTagged = next;
                                                    });
                                                    final prefs = await SharedPreferences.getInstance();
                                                    await prefs.setBool(_skipTaggedPrefKey, next);
                                                  },
                                                ),
                                                const Expanded(
                                                  child: Text(
                                                    'Skip fully tagged (Title + Artist)',
                                                    overflow: TextOverflow.ellipsis,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 4),
                                            TextField(
                                              controller: _searchController,
                                              decoration: InputDecoration(
                                                hintText: 'Search filename, title, artist...',
                                                prefixIcon: const Icon(Icons.search),
                                                suffixIcon: _searchQuery.isEmpty
                                                    ? null
                                                    : IconButton(
                                                        icon: const Icon(Icons.clear),
                                                        tooltip: 'Clear search',
                                                        onPressed: () {
                                                          _searchController.clear();
                                                          setState(() => _searchQuery = "");
                                                        },
                                                      ),
                                                isDense: true,
                                                border: const OutlineInputBorder(),
                                              ),
                                              onChanged: (val) => setState(() => _searchQuery = val),
                                            ),
                                            const SizedBox(height: 8),
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: DropdownButton<String>(
                                                    isExpanded: true,
                                                    value: _filterMode,
                                                    items: const [
                                                      DropdownMenuItem(
                                                        value: 'all',
                                                        child: Text('All', overflow: TextOverflow.ellipsis),
                                                      ),
                                                      DropdownMenuItem(
                                                        value: 'untagged',
                                                        child: Text('Untagged', overflow: TextOverflow.ellipsis),
                                                      ),
                                                      DropdownMenuItem(
                                                        value: 'tagged',
                                                        child: Text('Partially Tagged', overflow: TextOverflow.ellipsis),
                                                      ),
                                                      DropdownMenuItem(
                                                        value: 'no_cover',
                                                        child: Text('No Cover Art', overflow: TextOverflow.ellipsis),
                                                      ),
                                                    ],
                                                    onChanged: (val) => setState(() => _filterMode = val ?? 'all'),
                                                  ),
                                                ),
                                                const SizedBox(width: 12),
                                                Expanded(
                                                  child: DropdownButton<String>(
                                                    isExpanded: true,
                                                    value: _sortBy,
                                                    items: const [
                                                      DropdownMenuItem(
                                                        value: 'path',
                                                        child: Text('Sort: File', overflow: TextOverflow.ellipsis),
                                                      ),
                                                      DropdownMenuItem(
                                                        value: 'title',
                                                        child: Text('Sort: Title', overflow: TextOverflow.ellipsis),
                                                      ),
                                                      DropdownMenuItem(
                                                        value: 'artist',
                                                        child: Text('Sort: Artist', overflow: TextOverflow.ellipsis),
                                                      ),
                                                    ],
                                                    onChanged: (val) => setState(() => _sortBy = val ?? 'path'),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            if (_filterMode == 'no_cover' && skipTagged)
                                              const Padding(
                                                padding: EdgeInsets.only(top: 4),
                                                child: Text(
                                                  'Tip: uncheck "Skip fully tagged" above to include tagged files missing cover art.',
                                                  style: TextStyle(color: Colors.amber, fontSize: 12),
                                                ),
                                              ),
                                          ],
                                        )
                                      : const SizedBox.shrink(),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _statusMessage,
                                  maxLines: isNarrow ? 2 : 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                          const Divider(height: 1),
                        ],
                      ),
                    ),
                    if (_isLoading)
                      const SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (filtered.isEmpty)
                      const SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: EdgeInsets.all(16),
                            child: Text('No matching audio files found.', textAlign: TextAlign.center),
                          ),
                        ),
                      )
                    else
                      SliverList.builder(
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final fileItem = filtered[index];
                          final path = (fileItem["path"] ?? "").toString();
                          final relpath = (fileItem["relpath"] ?? "").toString();
                          final tags = fileItem["tags"] ?? {};
                          final title = (tags["title"] ?? "").toString();
                          final artist = (tags["artist"] ?? "").toString();
                          final subtitle = [
                            if (artist.isNotEmpty) artist,
                            if (title.isNotEmpty) '"$title"'
                          ].join(" - ");
                          final selected = _selectedPaths.contains(path);

                          return ListTile(
                            selected: _isSelectionMode && selected,
                            contentPadding: isNarrow
                                ? const EdgeInsets.symmetric(horizontal: 12)
                                : null,
                            horizontalTitleGap: isNarrow ? 10 : null,
                            leading: _isSelectionMode
                                ? Checkbox(
                                    value: selected,
                                    onChanged: (_) => _toggleSelection(path),
                                  )
                                : _leadingFor(fileItem),
                            title: Text(relpath, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                              subtitle.isEmpty ? 'No existing metadata tags' : subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ListenableBuilder(
                                  listenable: AudioPreviewPlayer.instance,
                                  builder: (context, _) {
                                    final isPlaying = AudioPreviewPlayer.instance.isPlayingPath(path);
                                    return IconButton(
                                      visualDensity: isNarrow ? VisualDensity.compact : null,
                                      icon: Icon(
                                        isPlaying
                                            ? Icons.pause_circle_outline
                                            : Icons.play_circle_outline,
                                      ),
                                      tooltip: isPlaying ? 'Pause' : 'Play preview',
                                      onPressed: () => AudioPreviewPlayer.instance
                                          .playOrToggle(path, label: relpath),
                                    );
                                  },
                                ),
                                if (!_isSelectionMode) ...[
                                  IconButton(
                                    visualDensity: isNarrow ? VisualDensity.compact : null,
                                    icon: const Icon(Icons.visibility_off_outlined),
                                    tooltip: 'Ignore file',
                                    onPressed: () => _ignoreFile(path, relpath),
                                  ),
                                  if (!isNarrow) const Icon(Icons.chevron_right),
                                ],
                              ],
                            ),
                            onLongPress: _isSelectionMode ? null : () => _enterSelectionMode(path),
                            onTap: _isSelectionMode
                                ? () => _toggleSelection(path)
                                : () async {
                                    final prefs = await SharedPreferences.getInstance();
                                    final appKey = prefs.getString("acoustid_app_key") ?? "";
                                    final userKey = prefs.getString("acoustid_user_key");
                                    final userAgent = prefs.getString("musicbrainz_user_agent");

                                    final cachePath = await _resolveCachePath();

                                    if (!context.mounted) return;
                                    final applied = await Navigator.push<bool>(
                                      context,
                                      MaterialPageRoute(
                                        builder: (context) => FileDetailScreen(
                                          filePath: path,
                                          rootPath: savedDir,
                                          cachePath: cachePath,
                                          appKey: appKey,
                                          userKey: userKey,
                                          userAgent: userAgent,
                                        ),
                                      ),
                                    );
                                    final updatedIgnored = await IgnoredFilesStore.load();
                                    if (!mounted) return;
                                    setState(() {
                                      _ignoredFiles = updatedIgnored;
                                      if (cachedFiles.isNotEmpty) {
                                        _statusMessage = _scanStatusMessage(cachedFiles.length);
                                      }
                                    });
                                    if (applied == true) {
                                      await _refreshFile(path);
                                    }
                                  },
                          );
                        },
                      ),
                  ],
                ),
              ),
              if (_isSelectionMode)
                Material(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  elevation: 4,
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: FilledButton.tonalIcon(
                              onPressed: _selectedPaths.isEmpty
                                  ? null
                                  : () => _ignoreFiles(_selectedPaths.toList()),
                              icon: const Icon(Icons.visibility_off_outlined),
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text('Ignore (${_selectedPaths.length})'),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _selectedPaths.isEmpty
                                  ? null
                                  : () {
                                      final chosen = cachedFiles
                                          .whereType<Map>()
                                          .map((e) => Map<String, dynamic>.from(e))
                                          .where((e) => _selectedPaths.contains(e["path"]))
                                          .toList();
                                      _openBulkMatch(preselectedFiles: chosen);
                                    },
                              icon: const Icon(Icons.auto_fix_high),
                              label: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text('Bulk Match (${_selectedPaths.length})'),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              const AudioPreviewBar(),
            ],
          );
        },
      ),
    );
  }
}

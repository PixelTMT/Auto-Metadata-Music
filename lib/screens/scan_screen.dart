import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../ffi/musicmeta_bridge.dart';
import '../models/bulk_match_item.dart';
import '../services/cache_store.dart';
import '../services/ignored_files_store.dart';
import 'bulk_match_screen.dart';
import 'file_detail_screen.dart';

class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key});

  @override
  State<ScanScreen> createState() => ScanScreenState();
}

class ScanScreenState extends State<ScanScreen> {
  static String savedDir = "";
  static bool skipTagged = true;
  static List<dynamic> cachedFiles = [];
  static final Map<String, Future<Uint8List?>> _coverFutures = {};

  bool _isLoading = false;
  String _statusMessage = "Select a music folder to begin scanning (local device scan only, zero network cost).";
  late MusicMetaBridge _bridge;

  String _searchQuery = "";
  String _filterMode = "all"; // all, untagged, tagged, no_cover
  String _sortBy = "path"; // path, title, artist
  Set<String> _ignoredFiles = {};

  @override
  void initState() {
    super.initState();
    _bridge = MusicMetaBridge();
    _loadSavedDir();
  }

  Future<void> _loadSavedDir() async {
    final prefs = await SharedPreferences.getInstance();
    final persistentDir = prefs.getString("saved_music_dir") ?? "";
    final ignored = await IgnoredFilesStore.load();
    if (!mounted) return;
    setState(() {
      _ignoredFiles = ignored;
      if (persistentDir.isNotEmpty && savedDir.isEmpty) {
        savedDir = persistentDir;
      }
      if (cachedFiles.isNotEmpty) {
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      }
    });
    if (savedDir.isNotEmpty && cachedFiles.isEmpty) {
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
    final updated = await IgnoredFilesStore.add(path);
    if (!mounted) return;
    setState(() {
      _ignoredFiles = updated;
      if (cachedFiles.isNotEmpty) {
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      }
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Ignored "$label"'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => _unignoreFile(path),
          ),
        ),
      );
  }

  Future<void> _unignoreFile(String path) async {
    final updated = await IgnoredFilesStore.remove(path);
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
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final sorted = _ignoredFiles.toList()..sort();
            return AlertDialog(
              title: Text('Ignored Files (${sorted.length})'),
              content: SizedBox(
                width: 480,
                height: 360,
                child: sorted.isEmpty
                    ? const Center(child: Text('No ignored files.'))
                    : ListView.builder(
                        itemCount: sorted.length,
                        itemBuilder: (context, index) {
                          final filePath = sorted[index];
                          final name = filePath.split(RegExp(r'[/\\]')).last;
                          return ListTile(
                            dense: true,
                            title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(filePath, maxLines: 1, overflow: TextOverflow.ellipsis),
                            trailing: IconButton(
                              icon: const Icon(Icons.restore),
                              tooltip: 'Un-ignore',
                              onPressed: () async {
                                await _unignoreFile(filePath);
                                setDialogState(() {});
                              },
                            ),
                          );
                        },
                      ),
              ),
              actions: [
                if (sorted.isNotEmpty)
                  TextButton(
                    onPressed: () async {
                      await _clearIgnoredFiles();
                      setDialogState(() {});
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

  Future<void> _pickFolder() async {
    String? result = await FilePicker.getDirectoryPath();
    if (result != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString("saved_music_dir", result);
      setState(() {
        savedDir = result;
      });
      _scanFolder(result);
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
      _statusMessage = "Scanning local files...";
    });

    final res = await _bridge.scanDirAsync(dir, skipTagged);
    if (!mounted) return;

    setState(() {
      _isLoading = false;
      if (res.containsKey("error")) {
        _statusMessage = "Error: ${res["error"]}";
        cachedFiles = [];
      } else {
        cachedFiles = res["files"] ?? [];
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      }
    });
  }

  Future<void> _refreshFile(String path) async {
    _coverFutures.remove(path);
    final updated = await _bridge.readFileAsync(path, savedDir);
    if (!mounted || updated.containsKey("error")) return;
    setState(() {
      final idx = cachedFiles.indexWhere((item) => item["path"] == path);
      if (idx != -1) {
        cachedFiles[idx] = updated;
      }
    });
  }

  Future<void> _openBulkMatch() async {
    if (savedDir.isEmpty || _isLoading) return;

    final prefs = await SharedPreferences.getInstance();
    final appKey = prefs.getString("acoustid_app_key") ?? "";
    final userKey = prefs.getString("acoustid_user_key");
    final userAgent = prefs.getString("musicbrainz_user_agent");
    final cachePath = await _resolveCachePath();
    if (!mounted) return;

    var ignoreIgnoredFiles = true;
    var ignoreAlreadyTagged = true;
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
            final maxFiles = limitToBatch ? parsedLimit : null;
            final needsFullRescan = !ignoreAlreadyTagged && skipTagged;
            final previewTargets = needsFullRescan
                ? null
                : selectBulkTargetFiles(
                    cachedFiles,
                    ignoredFiles: _ignoredFiles,
                    ignoreIgnoredFiles: ignoreIgnoredFiles,
                    ignoreAlreadyTagged: ignoreAlreadyTagged,
                  );
            final totalEligible = previewTargets?.length ?? 0;
            final matchedCount = (maxFiles != null && maxFiles > 0 && totalEligible > maxFiles)
                ? maxFiles
                : totalEligible;

            return AlertDialog(
              title: const Text('Bulk Match Options'),
              content: SizedBox(
                width: 440,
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
                      subtitle: const Text('Matches the current scanner skip setting'),
                      onChanged: (val) =>
                          setDialogState(() => ignoreAlreadyTagged = val ?? true),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment<bool>(
                          value: true,
                          label: Text('Match first N'),
                        ),
                        ButtonSegment<bool>(
                          value: false,
                          label: Text('Match all'),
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
                          : needsFullRescan
                              ? (limitToBatch
                                  ? 'Will scan all files in the folder and match up to $parsedLimit file(s) (cached results reused).'
                                  : 'Will scan all files in the folder to include already-tagged files (cached results reused).')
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
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                FilledButton.icon(
                  onPressed: (!isLimitValid ||
                          (previewTargets != null && previewTargets.isEmpty))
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

    final maxFiles = limitToBatch
        ? int.tryParse(batchSizeController.text.trim())
        : null;
    batchSizeController.dispose();

    if (start != true || !mounted) return;
    if (limitToBatch && (maxFiles == null || maxFiles <= 0)) return;

    final needsFullRescan = !ignoreAlreadyTagged && skipTagged;
    final initialFiles = needsFullRescan
        ? <Map<String, dynamic>>[]
        : selectBulkTargetFiles(
            cachedFiles,
            ignoredFiles: _ignoredFiles,
            ignoreIgnoredFiles: ignoreIgnoredFiles,
            ignoreAlreadyTagged: ignoreAlreadyTagged,
            maxFiles: maxFiles,
          );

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
          needsFullRescan: needsFullRescan,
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
      if (cachedFiles.isNotEmpty) {
        _statusMessage = _scanStatusMessage(cachedFiles.length);
      }
    });

    if (appliedPaths != null && appliedPaths.isNotEmpty) {
      for (final path in appliedPaths) {
        await _refreshFile(path);
      }
    }
  }

  List<dynamic> get _filteredFiles {
    var list = cachedFiles.where((fileItem) {
      final path = (fileItem["path"] ?? "").toString();
      if (_ignoredFiles.contains(path)) {
        return false;
      }

      final relpath = (fileItem["relpath"] ?? "").toLowerCase();
      final tags = fileItem["tags"] ?? {};
      final title = (tags["title"] ?? "").toLowerCase();
      final artist = (tags["artist"] ?? "").toLowerCase();

      // Search query
      if (_searchQuery.isNotEmpty) {
        final q = _searchQuery.toLowerCase();
        if (!relpath.contains(q) && !title.contains(q) && !artist.contains(q)) {
          return false;
        }
      }

      // Filter mode
      if (_filterMode == "untagged") {
        if (title.isNotEmpty || artist.isNotEmpty) return false;
      } else if (_filterMode == "tagged") {
        if (title.isEmpty && artist.isEmpty) return false;
      } else if (_filterMode == "no_cover") {
        if (fileItem["has_cover"] == true) return false;
      }
      return true;
    }).toList();

    // Sorting
    list.sort((a, b) {
      if (_sortBy == "title") {
        final ta = (a["tags"]?["title"] ?? "").toString();
        final tb = (b["tags"]?["title"] ?? "").toString();
        return ta.compareTo(tb);
      } else if (_sortBy == "artist") {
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

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredFiles;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Local Music Scanner'),
        actions: [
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
            onPressed: savedDir.isNotEmpty ? () => _scanFolder(savedDir) : null,
            tooltip: 'Rescan Folder',
          )
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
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
                const SizedBox(height: 8),
                Row(
                  children: [
                    Checkbox(
                      value: skipTagged,
                      onChanged: (val) {
                        setState(() {
                          skipTagged = val ?? true;
                        });
                        if (savedDir.isNotEmpty) _scanFolder(savedDir);
                      },
                    ),
                    const Text('Skip fully tagged (Title + Artist)'),
                    const Spacer(),
                    Text('${filtered.length} shown', style: const TextStyle(color: Colors.grey)),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        decoration: const InputDecoration(
                          hintText: 'Search filename, title, artist...',
                          prefixIcon: Icon(Icons.search),
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (val) => setState(() => _searchQuery = val),
                      ),
                    ),
                    const SizedBox(width: 8),
                    DropdownButton<String>(
                      value: _filterMode,
                      items: const [
                        DropdownMenuItem(value: 'all', child: Text('All')),
                        DropdownMenuItem(value: 'untagged', child: Text('Untagged')),
                        DropdownMenuItem(value: 'tagged', child: Text('Partially Tagged')),
                        DropdownMenuItem(value: 'no_cover', child: Text('No Cover Art')),
                      ],
                      onChanged: (val) => setState(() => _filterMode = val ?? 'all'),
                    ),
                    const SizedBox(width: 8),
                    DropdownButton<String>(
                      value: _sortBy,
                      items: const [
                        DropdownMenuItem(value: 'path', child: Text('Sort: File')),
                        DropdownMenuItem(value: 'title', child: Text('Sort: Title')),
                        DropdownMenuItem(value: 'artist', child: Text('Sort: Artist')),
                      ],
                      onChanged: (val) => setState(() => _sortBy = val ?? 'path'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(_statusMessage, style: const TextStyle(color: Colors.grey, fontSize: 12)),
                if (_filterMode == 'no_cover' && skipTagged)
                  const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: Text(
                      'Tip: uncheck "Skip fully tagged" above to include tagged files missing cover art.',
                      style: TextStyle(color: Colors.amber, fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : filtered.isEmpty
                    ? const Center(child: Text('No matching audio files found.'))
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final fileItem = filtered[index];
                          final path = fileItem["path"] ?? "";
                          final relpath = fileItem["relpath"] ?? "";
                          final tags = fileItem["tags"] ?? {};
                          final title = tags["title"] ?? "";
                          final artist = tags["artist"] ?? "";
                          final subtitle = [
                            if (artist.isNotEmpty) artist,
                            if (title.isNotEmpty) '"$title"'
                          ].join(" - ");

                          return ListTile(
                            leading: _leadingFor(fileItem),
                            title: Text(relpath, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text(subtitle.isEmpty ? 'No existing metadata tags' : subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.visibility_off_outlined),
                                  tooltip: 'Ignore file',
                                  onPressed: () => _ignoreFile(path, relpath),
                                ),
                                const Icon(Icons.chevron_right),
                              ],
                            ),
                            onTap: () async {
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
          ),
        ],
      ),
    );
  }
}

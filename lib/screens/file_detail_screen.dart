import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import '../ffi/musicmeta_bridge.dart';
import '../services/audio_preview_player.dart';
import '../services/ignored_files_store.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/audio_preview_bar.dart';

class FileDetailScreen extends StatefulWidget {
  final String filePath;
  final String rootPath;
  final String cachePath;
  final String appKey;
  final String? userKey;
  final String? userAgent;

  const FileDetailScreen({
    super.key,
    required this.filePath,
    required this.rootPath,
    required this.cachePath,
    required this.appKey,
    this.userKey,
    this.userAgent,
  });

  @override
  State<FileDetailScreen> createState() => _FileDetailScreenState();
}

class _FileDetailScreenState extends State<FileDetailScreen> {
  bool _isLoading = true;
  bool _isApplying = false;
  Map<String, dynamic>? _proposal;
  String _errorMessage = "";
  String _errorTitle = "Could not process this file:";
  bool _noCover = false;
  bool _needsRepair = false;
  int _selectedIndex = 0;
  late MusicMetaBridge _bridge;

  @override
  void initState() {
    super.initState();
    _bridge = MusicMetaBridge();
    _checkAndProcess();
  }

  Future<void> _checkAndProcess() async {
    setState(() {
      _isLoading = true;
      _errorMessage = "";
      _errorTitle = "Could not process this file:";
    });

    try {
      final repairNeeded = await _bridge.checkRepairAsync(widget.filePath);
      if (!mounted) return;
      setState(() {
        _needsRepair = repairNeeded;
      });

      final res = await MusicMetaBridge.processFileShared(
        path: widget.filePath,
        root: widget.rootPath,
        cachePath: widget.cachePath,
        appKey: widget.appKey,
        userKey: widget.userKey,
        userAgent: widget.userAgent,
      );
      if (!mounted) return;

      setState(() {
        _isLoading = false;
        if (res == null) {
          _errorMessage = "Received null response from processing engine.";
        } else if (res.containsKey("error") && res["error"] != null) {
          _errorMessage = res["error"].toString();
        } else {
          _proposal = res;
          _selectedIndex = 0;
        }
      });
    } catch (e, stack) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = "Exception: $e\n$stack";
      });
    }
  }

  Future<void> _repairFile() async {
    setState(() => _isLoading = true);
    try {
      await AudioPreviewPlayer.instance.stopIfPlaying(widget.filePath);
      final ok = await _bridge.repairFileAsync(widget.filePath);
      if (!mounted) return;
      if (ok) {
        _checkAndProcess();
      } else {
        setState(() {
          _isLoading = false;
          _errorMessage = "Failed to repair file.";
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = "Repair exception: $e";
      });
    }
  }

  Future<void> _applyTags() async {
    if (_proposal == null) return;
    setState(() => _isApplying = true);

    try {
      await AudioPreviewPlayer.instance.stopIfPlaying(widget.filePath);
      final candidates = (_proposal!["candidates"] as List?) ?? const [];
      final selected = candidates.isNotEmpty && _selectedIndex < candidates.length
          ? candidates[_selectedIndex] as Map<String, dynamic>
          : null;
      final proposedFields = (selected?["fields"] ?? _proposal!["proposed"]) ?? {};
      final releaseId = (selected?["release_id"] ?? _proposal!["release_id"])?.toString();

      final res = await _bridge.applyProposalAsync(
            widget.filePath,
            proposedFields,
            releaseId,
            _noCover,
            widget.userAgent,
          );
      if (!mounted) return;

      setState(() => _isApplying = false);

      if (res != null && res["success"] == true) {
        await MusicMetaBridge.notifyMediaScanner(widget.filePath);
        if (!mounted) return;
        final coverErr = res["cover_error"]?.toString();
        final msg = _noCover
            ? 'Tags applied successfully!'
            : (coverErr != null && coverErr.isNotEmpty)
                ? 'Tags applied, but cover art failed: $coverErr'
                : 'Tags and cover art applied successfully!';
        showAppSnackBar(context, msg);
        Navigator.pop(context, true);
      } else {
        setState(() {
          _errorTitle = "Could not apply tags to this file:";
          _errorMessage = res?["error"]?.toString() ?? "Failed to apply tags.";
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isApplying = false;
        _errorTitle = "Could not apply tags to this file:";
        _errorMessage = "Apply exception: $e";
      });
    }
  }

  Future<void> _ignoreFile() async {
    await IgnoredFilesStore.add(widget.filePath);
    if (!mounted) return;
    final filename = widget.filePath.split(RegExp(r'[/\\]')).last;
    showAppSnackBar(context, 'Ignored "$filename"');
    Navigator.pop(context, false);
  }

  Map<String, dynamic>? _selectedCandidate() {
    final list = _proposal?["candidates"] as List?;
    if (list == null || list.isEmpty || _selectedIndex >= list.length) return null;
    return list[_selectedIndex] as Map<String, dynamic>;
  }

  Map<String, dynamic> _currentFields() {
    final fields = _selectedCandidate()?["fields"] ?? _proposal?["proposed"];
    return fields is Map ? Map<String, dynamic>.from(fields) : const {};
  }

  Map<String, dynamic> _currentChanges() {
    final changes = _selectedCandidate()?["changes"] ?? _proposal?["changes"];
    return changes is Map ? Map<String, dynamic>.from(changes) : const {};
  }

  Widget _buildCandidateList() {
    final list = (_proposal?["candidates"] as List?) ?? const [];
    if (list.isEmpty) return const SizedBox.shrink();
    return Card(
      child: Column(
        children: [
          for (var i = 0; i < list.length; i++)
            _candidateTile(i, list[i] as Map<String, dynamic>),
        ],
      ),
    );
  }

  Widget _candidateTile(int index, Map<String, dynamic> c) {
    final coverUrl = c["cover_url"]?.toString();
    final score = (c["score"] as num?)?.toStringAsFixed(2) ?? "";
    final durMs = c["duration_ms"] as int?;
    final dur = durMs == null ? "" : "${(durMs / 60000).floor()}:${((durMs / 1000) % 60).floor().toString().padLeft(2, '0')}";
    final selected = index == _selectedIndex;
    final subtitle = [
      c["artist"]?.toString() ?? "",
      c["release_title"]?.toString() ?? "",
    ].where((s) => s.isNotEmpty).join("  •  ");

    return ListTile(
      selected: selected,
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          width: 48,
          height: 48,
          child: coverUrl == null || coverUrl.isEmpty
              ? const Icon(Icons.music_note)
              : Image.network(
                  coverUrl,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const Icon(Icons.music_note),
                ),
        ),
      ),
      title: Text(c["title"]?.toString() ?? "", maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text([subtitle, if (dur.isNotEmpty) dur, 'match $score'].where((s) => s.isNotEmpty).join("  •  "), maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: selected ? const Icon(Icons.check_circle, color: Colors.green) : null,
      onTap: () => setState(() => _selectedIndex = index),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filename = widget.filePath.split(Platform.pathSeparator).last;

    return Scaffold(
      appBar: AppBar(
        title: Text(filename, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            icon: const Icon(Icons.visibility_off_outlined),
            tooltip: 'Ignore file',
            onPressed: _isApplying ? null : _ignoreFile,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 16),
                    Text(
                      'Analyzing audio fingerprint & querying MusicBrainz...',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            )
          : _errorMessage.isNotEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        const Icon(Icons.error_outline, color: Colors.red, size: 48),
                        const SizedBox(height: 12),
                        Text(_errorTitle, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                        const SizedBox(height: 8),
                        SelectableText(_errorMessage, textAlign: TextAlign.center, style: const TextStyle(color: Colors.redAccent)),
                        const SizedBox(height: 20),
                        ElevatedButton.icon(
                          onPressed: _checkAndProcess,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry'),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: _ignoreFile,
                          icon: const Icon(Icons.visibility_off_outlined),
                          label: const Text('Ignore File'),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16.0),
                  children: [
                    AudioPreviewBar(
                      fixedPath: widget.filePath,
                      fixedLabel: filename,
                    ),
                    const SizedBox(height: 12),
                    if (_needsRepair) ...[
                      Card(
                        color: Colors.orange.shade900,
                        child: Padding(
                          padding: const EdgeInsets.all(12.0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Stray ID3 Header Detected', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                              const SizedBox(height: 4),
                              const Text('This MP4/M4A file has an accidental ID3 header prepended. Repairing restores the file byte-exact.'),
                              const SizedBox(height: 8),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
                                onPressed: _repairFile,
                                child: const Text('Repair File Now'),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text('Confidence:', style: TextStyle(fontWeight: FontWeight.bold)),
                        Chip(
                          label: Text((_proposal?["confidence"] ?? "none").toString().toUpperCase()),
                          visualDensity: VisualDensity.compact,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          backgroundColor: _proposal?["confidence"] == "high"
                              ? Colors.green.shade800
                              : _proposal?["confidence"] == "medium"
                                  ? Colors.amber.shade800
                                  : Colors.red.shade800,
                        ),
                        Text('Source: ${_proposal?["source"] ?? "unknown"}', style: const TextStyle(color: Colors.grey)),
                      ],
                    ),
                    const SizedBox(height: 16),
                    const Text('Proposed Metadata Tags', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    _buildCandidateList(),
                    const SizedBox(height: 16),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12.0),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final stackRows = constraints.maxWidth < 340;
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                ..._currentFields().entries.map((e) {
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(vertical: 4.0),
                                    child: stackRows
                                        ? Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(e.key, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.purpleAccent)),
                                              const SizedBox(height: 2),
                                              Text('${e.value}'),
                                            ],
                                          )
                                        : Row(
                                            children: [
                                              SizedBox(width: 110, child: Text(e.key, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.purpleAccent))),
                                              Expanded(child: Text('${e.value}')),
                                            ],
                                          ),
                                  );
                                }),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text('Changes vs Existing Tags', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12.0),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final stackRows = constraints.maxWidth < 340;
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (_currentChanges().isEmpty)
                                  const Text('No tag changes needed (already matches or empty existing).', style: TextStyle(color: Colors.grey))
                                else
                                  ..._currentChanges().entries.map((e) {
                                    final change = e.value as Map<String, dynamic>;
                                    final diffText = '${change["old"] ?? "—"}  ➔  ${change["new"] ?? "—"}';
                                    return Padding(
                                      padding: const EdgeInsets.symmetric(vertical: 4.0),
                                      child: stackRows
                                          ? Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text(e.key, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.blueAccent)),
                                                const SizedBox(height: 2),
                                                Text(diffText),
                                              ],
                                            )
                                          : Row(
                                              children: [
                                                SizedBox(width: 110, child: Text(e.key, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.blueAccent))),
                                                Expanded(child: Text(diffText)),
                                              ],
                                            ),
                                    );
                                  }),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    SwitchListTile(
                      title: const Text('Skip downloading Cover Art'),
                      subtitle: const Text('Embeds front cover art from MusicBrainz when disabled'),
                      value: _noCover,
                      onChanged: (val) => setState(() => _noCover = val),
                    ),
                    const SizedBox(height: 24),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.deepPurple,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      onPressed: _isApplying ? null : _applyTags,
                      icon: _isApplying
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.check),
                      label: Text(_isApplying ? 'Applying Tags...' : 'Apply Tags & Cover to File'),
                    ),
                  ],
                ),
    );
  }
}

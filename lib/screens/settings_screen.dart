import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/cache_store.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _appKeyController = TextEditingController();
  final _userKeyController = TextEditingController();
  final _userAgentController = TextEditingController();
  bool _saved = false;
  int _cacheSizeBytes = 0;
  bool _isDeletingCache = false;

  @override
  void initState() {
    super.initState();
    _loadSettings();
    _refreshCacheSize();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _appKeyController.text = prefs.getString("acoustid_app_key") ?? "";
      _userKeyController.text = prefs.getString("acoustid_user_key") ?? "";
      _userAgentController.text = prefs.getString("musicbrainz_user_agent") ?? "";
    });
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString("acoustid_app_key", _appKeyController.text.trim());
    await prefs.setString("acoustid_user_key", _userKeyController.text.trim());
    await prefs.setString("musicbrainz_user_agent", _userAgentController.text.trim());
    setState(() {
      _saved = true;
    });
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _saved = false);
    });
  }

  Future<void> _refreshCacheSize() async {
    final size = await CacheStore.sizeBytes();
    if (!mounted) return;
    setState(() => _cacheSizeBytes = size);
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return 'Empty (0 B)';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Future<void> _confirmDeleteCache() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete Cache?'),
        content: const Text(
          'This clears cached audio fingerprints, AcoustID, and MusicBrainz lookups. '
          'Next match will re-query online sources.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isDeletingCache = true);
    final deleted = await CacheStore.delete();
    await _refreshCacheSize();
    if (!mounted) return;
    setState(() => _isDeletingCache = false);

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(deleted ? 'Cache deleted.' : 'Cache was already empty.')),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings & API Keys'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16.0),
        children: [
          const Text(
            'AcoustID & MusicBrainz Configuration',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          const Text(
            'MusicMeta queries free sources (AcoustID and MusicBrainz). Register a free application key at acoustid.org/new-application.',
            style: TextStyle(color: Colors.grey, fontSize: 13),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _appKeyController,
            decoration: const InputDecoration(
              labelText: 'AcoustID Application Key (Client)',
              border: OutlineInputBorder(),
              hintText: 'e.g. ryiw_PK-jAU',
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _userKeyController,
            decoration: const InputDecoration(
              labelText: 'AcoustID User Key (Required for 2027+)',
              border: OutlineInputBorder(),
              hintText: 'Optional user connect key',
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _userAgentController,
            decoration: const InputDecoration(
              labelText: 'MusicBrainz User-Agent Contact',
              border: OutlineInputBorder(),
              hintText: 'MusicMeta/0.1 (your-email@example.com)',
            ),
          ),
          const SizedBox(height: 24),
          ElevatedButton.icon(
            onPressed: _saveSettings,
            icon: const Icon(Icons.save),
            label: const Text('Save Settings'),
          ),
          if (_saved) ...[
            const SizedBox(height: 12),
            const Center(
              child: Text(
                'Settings saved successfully!',
                style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold),
              ),
            ),
          ],
          const SizedBox(height: 32),
          const Divider(),
          const SizedBox(height: 16),
          const Text(
            'Cache',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(
            'Cached fingerprints, AcoustID, and MusicBrainz lookups: ${_formatBytes(_cacheSizeBytes)}',
            style: const TextStyle(color: Colors.grey, fontSize: 13),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: (_isDeletingCache || _cacheSizeBytes == 0) ? null : _confirmDeleteCache,
            icon: const Icon(Icons.delete_outline),
            label: Text(_isDeletingCache ? 'Deleting Cache...' : 'Delete Cache'),
          ),
        ],
      ),
    );
  }
}

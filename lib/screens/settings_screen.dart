import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  @override
  void initState() {
    super.initState();
    _loadSettings();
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
        ],
      ),
    );
  }
}

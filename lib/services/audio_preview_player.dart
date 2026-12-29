import 'dart:async';
import 'dart:io';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

class AudioPreviewPlayer extends ChangeNotifier {
  AudioPreviewPlayer._();
  static final AudioPreviewPlayer instance = AudioPreviewPlayer._();

  AudioPlayer? _player;
  final List<StreamSubscription<dynamic>> _subs = [];

  String? _currentPath;
  String? _currentLabel;
  PlayerState _state = PlayerState.stopped;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isLoading = false;
  String? _error;

  String? get currentPath => _currentPath;
  String? get currentLabel => _currentLabel;
  PlayerState get state => _state;
  bool get isPlaying => _state == PlayerState.playing;
  bool get hasTrack => _currentPath != null;
  Duration get position => _position;
  Duration get duration => _duration;
  bool get isLoading => _isLoading;
  String? get error => _error;

  bool isCurrent(String path) => _currentPath == path;
  bool isPlayingPath(String path) => _currentPath == path && isPlaying;

  AudioPlayer _ensurePlayer() {
    if (_player != null) return _player!;
    final player = AudioPlayer();
    _player = player;
    _subs.add(
      player.onPlayerStateChanged.listen((s) {
        _state = s;
        if (s == PlayerState.completed) {
          _position = Duration.zero;
          _state = PlayerState.stopped;
        }
        notifyListeners();
      }),
    );
    _subs.add(
      player.onPositionChanged.listen((pos) {
        _position = pos;
        notifyListeners();
      }),
    );
    _subs.add(
      player.onDurationChanged.listen((dur) {
        _duration = dur;
        notifyListeners();
      }),
    );
    return player;
  }

  Future<void> playOrToggle(String path, {String? label}) async {
    if (path.isEmpty) return;

    if (_currentPath == path) {
      if (_state == PlayerState.playing) {
        await pause();
        return;
      }
      if (_state == PlayerState.paused) {
        await resume();
        return;
      }
    }

    _error = null;
    _isLoading = true;
    _currentPath = path;
    _currentLabel = label ?? path.split(RegExp(r'[/\\]')).last;
    _position = Duration.zero;
    _duration = Duration.zero;
    notifyListeners();

    try {
      if (!await File(path).exists()) {
        throw const FileSystemException('Audio file not found');
      }
      final player = _ensurePlayer();
      await player.stop();
      await player.play(DeviceFileSource(path));
      _state = PlayerState.playing;
    } catch (e) {
      _error = 'Playback error: $e';
      _state = PlayerState.stopped;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> pause() async {
    final player = _player;
    if (player == null) return;
    try {
      await player.pause();
      _state = PlayerState.paused;
      notifyListeners();
    } catch (e) {
      _error = 'Playback error: $e';
      notifyListeners();
    }
  }

  Future<void> resume() async {
    final player = _player;
    if (player == null) return;
    try {
      await player.resume();
      _state = PlayerState.playing;
      notifyListeners();
    } catch (e) {
      _error = 'Playback error: $e';
      notifyListeners();
    }
  }

  Future<void> seek(Duration target) async {
    final player = _player;
    if (player == null) return;
    try {
      await player.seek(target);
      _position = target;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> stop() async {
    final player = _player;
    _currentPath = null;
    _currentLabel = null;
    _position = Duration.zero;
    _duration = Duration.zero;
    _state = PlayerState.stopped;
    _isLoading = false;
    _error = null;
    if (player != null) {
      try {
        await player.stop();
        await player.release();
      } catch (_) {}
    }
    notifyListeners();
  }

  /// Releases file handles before modifying or repairing a track on disk.
  Future<void> stopIfPlaying(String path) async {
    if (_currentPath == path) {
      await stop();
    }
  }

  @override
  void dispose() {
    for (final sub in _subs) {
      sub.cancel();
    }
    _subs.clear();
    _player?.dispose();
    _player = null;
    super.dispose();
  }
}

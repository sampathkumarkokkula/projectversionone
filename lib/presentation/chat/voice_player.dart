import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

/// Plays one voice message at a time, straight from memory: the audio goes
/// from the encrypted database to the Android media player without a
/// decrypted copy on disk.
class VoicePlayback extends ChangeNotifier {
  VoicePlayback._();

  static final VoicePlayback instance = VoicePlayback._();

  AudioPlayer? _player;
  String? _current;
  bool _playing = false;
  Duration _position = Duration.zero;
  Duration? _duration;

  bool isCurrent(String messageId) => _current == messageId;
  bool isPlaying(String messageId) => _current == messageId && _playing;
  Duration positionOf(String messageId) => _current == messageId ? _position : Duration.zero;
  Duration? durationOf(String messageId) => _current == messageId ? _duration : null;

  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;
    final player = AudioPlayer();
    player.onPositionChanged.listen((position) {
      _position = position;
      notifyListeners();
    });
    player.onDurationChanged.listen((duration) {
      _duration = duration;
      notifyListeners();
    });
    player.onPlayerStateChanged.listen((state) {
      _playing = state == PlayerState.playing;
      notifyListeners();
    });
    player.onPlayerComplete.listen((_) {
      _current = null;
      _playing = false;
      _position = Duration.zero;
      notifyListeners();
    });
    _player = player;
    return player;
  }

  /// Plays [messageId] (loading its audio with [load]), or pauses / resumes
  /// it when it is the current one.
  Future<void> toggle(String messageId, Future<Uint8List?> Function() load) async {
    final player = _ensurePlayer();
    if (_current == messageId) {
      _playing ? await player.pause() : await player.resume();
      return;
    }
    await player.stop();
    final bytes = await load();
    if (bytes == null) return;
    _current = messageId;
    _position = Duration.zero;
    _duration = null;
    notifyListeners();
    await player.play(BytesSource(bytes, mimeType: 'audio/mp4'));
  }

  Future<void> seek(String messageId, Duration to) async {
    if (_current == messageId) await _player?.seek(to);
  }

  /// Stops playback (leaving a chat, locking, going to the background).
  Future<void> stop() async {
    if (_current == null && !_playing) return;
    _current = null;
    _playing = false;
    _position = Duration.zero;
    _duration = null;
    notifyListeners();
    try {
      await _player?.stop();
    } on Object {
      // Nothing was playing.
    }
  }
}

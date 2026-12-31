import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// A finished recording.
class VoiceClip {
  const VoiceClip(this.bytes, this.durationMs);

  /// AAC in an MPEG-4 (.m4a) file.
  final Uint8List bytes;
  final int durationMs;
}

/// Records voice messages: mono AAC at 32 kbit/s (about 240 KB a minute).
///
/// The recorder writes to a file in BVM's private cache; the file is read
/// and deleted as soon as the recording stops or is cancelled, and any
/// leftover (app killed while recording) is deleted before the next one.
class VoiceRecorder {
  final AudioRecorder _recorder = AudioRecorder();
  final Stopwatch _watch = Stopwatch();
  String? _path;

  Duration get elapsed => _watch.elapsed;

  bool get isRecording => _path != null;

  /// Asks for the microphone permission when needed.
  Future<bool> hasPermission() => _recorder.hasPermission();

  Future<void> start() async {
    final dir = await _dir();
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    final path = '${dir.path}/${DateTime.now().microsecondsSinceEpoch}.m4a';
    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        bitRate: 32000,
        sampleRate: 44100,
        numChannels: 1,
        autoGain: true,
        noiseSuppress: true,
      ),
      path: path,
    );
    _path = path;
    _watch
      ..reset()
      ..start();
  }

  /// Stops and returns the recording; null when nothing usable was recorded.
  Future<VoiceClip?> stop() async {
    final expected = _path;
    if (expected == null) return null;
    _path = null;
    _watch.stop();
    final durationMs = _watch.elapsedMilliseconds;
    final path = await _recorder.stop() ?? expected;
    final file = File(path);
    try {
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      return bytes.isEmpty || durationMs < 500 ? null : VoiceClip(bytes, durationMs);
    } finally {
      await _deleteQuietly(file);
    }
  }

  Future<void> cancel() async {
    final path = _path;
    _path = null;
    _watch.stop();
    try {
      await _recorder.cancel();
    } on Object {
      // Not recording.
    }
    if (path != null) await _deleteQuietly(File(path));
  }

  Future<void> dispose() async {
    await cancel();
    await _recorder.dispose();
  }

  static Future<Directory> _dir() async => Directory('${(await getTemporaryDirectory()).path}/voice');

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on Object {
      // Already gone.
    }
  }
}

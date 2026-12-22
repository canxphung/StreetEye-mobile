import 'dart:async';
import 'dart:collection';
import 'package:audio_session/audio_session.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'radar_models.dart';

class AudioRadarService {
  final FlutterTts _tts = FlutterTts();
  final Queue<String> _queue = Queue<String>();
  bool _isSpeaking = false;
  bool _muted = false;
  bool _initialized = false;
  AudioSession? _session;

  bool get muted => _muted;
  set muted(bool value) {
    _muted = value;
    if (value) {
      unawaited(stop());
    }
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    _session = await AudioSession.instance;
    await _session!.configure(const AudioSessionConfiguration(
      avAudioSessionCategory: AVAudioSessionCategory.playback,
      avAudioSessionCategoryOptions: AVAudioSessionCategoryOptions.duckOthers,
      androidAudioAttributes: AndroidAudioAttributes(
        contentType: AndroidAudioContentType.speech,
        usage: AndroidAudioUsage.assistanceNavigationGuidance,
      ),
      androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransientMayDuck,
    ));

    await _tts.setLanguage('vi-VN');
    await _tts.setSpeechRate(0.52);
    await _tts.setVolume(1.0);

    _tts.setCompletionHandler(() async {
      _isSpeaking = false;
      await _session?.setActive(false); // Restores Spotify/YouTube volume
      _processQueue();
    });
  }

  void speakHazard(HazardPoint h) {
    if (_muted) return;
    final label = switch (h.type) {
      'pothole' => 'ổ gà',
      'roadwork' => 'công trình đang thi công',
      'flood' => 'đoạn đường ngập nước',
      _ => 'điểm nguy hiểm',
    };
    enqueue('Chú ý, phía trước có $label.');
  }

  void enqueue(String text) {
    if (_muted) return;
    _queue.add(text);
    if (!_isSpeaking) _processQueue();
  }

  Future<void> _processQueue() async {
    if (_muted || _queue.isEmpty) return;
    _isSpeaking = true;
    final text = _queue.removeFirst();

    await _session?.setActive(true); // Ducks background music
    await _tts.speak(text);
  }

  /// Clears queued alerts and stops active speech (used when ending a trip).
  Future<void> stop() async {
    _queue.clear();
    _isSpeaking = false;
    try {
      await _tts.stop();
    } on Exception {
      // Ignore TTS engine teardown issues on devices without speech data.
    }
    try {
      await _session?.setActive(false);
    } on Exception {
      // Ignore audio session deactivation failures.
    }
  }

  Future<void> dispose() => stop();
}

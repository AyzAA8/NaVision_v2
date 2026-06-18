import 'dart:io';
import 'package:flutter_tts/flutter_tts.dart';

class TTSService {
  final FlutterTts _tts = FlutterTts();

  bool _initialized = false;

  // Debounce map (for object detection / repeated speech)
  final Map<String, DateTime> _lastSpoken = {};
  static const int _debounceSeconds = 3;

  // ---------------- INIT ----------------
  Future<void> init() async {
    if (_initialized) return;

    await _tts.setLanguage('en-US');
    await _tts.setSpeechRate(0.45);
    await _tts.setVolume(1.0);
    await _tts.setPitch(1.0);

    if (Platform.isAndroid) {
      await _tts.setVoice({"name": "en-us-x-iom-local", "locale": "en-US"});
    } else if (Platform.isIOS) {
      await _tts.setVoice({"name": "Samantha", "locale": "en-US"});
    }

    _initialized = true;
  }

  // ---------------- BASIC SPEAK ----------------
  Future<void> speak(String text) async {
    await init();

    if (text.trim().isEmpty) return;

    await _tts.speak(text);
  }

  Future<void> speakAlert(String label, String level, double distance) async {
    final dist = distance.toStringAsFixed(1);

    final message = level == 'danger'
        ? 'Warning! $label $dist meters ahead'
        : '$label ahead, $dist meters';

    await _tts.speak(message);
  }

  // ---------------- SMART SPEAK (WITH DEBOUNCE) ----------------
  Future<void> speakObject({
    required String label,
    required String level,
    required double distance,
  }) async {
    await init();

    final now = DateTime.now();
    final last = _lastSpoken[label];

    // Prevent repeating same object too quickly
    if (last != null && now.difference(last).inSeconds < _debounceSeconds) {
      return;
    }

    _lastSpoken[label] = now;

    final distStr = distance.toStringAsFixed(1);

    final message = level == 'danger'
        ? 'Warning! $label $distStr meters ahead'
        : '$label ahead, $distStr meters';

    await _tts.speak(message);
  }

  // ---------------- STOP ----------------
  Future<void> stop() async {
    await _tts.stop();
  }

  // ---------------- CLEANUP ----------------
  void dispose() {
    _tts.stop();
  }
}

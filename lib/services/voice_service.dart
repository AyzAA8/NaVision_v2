import 'package:speech_to_text/speech_to_text.dart';

class VoiceService {
  final SpeechToText _speech = SpeechToText();
  bool _initialized = false;

  Future<void> init({required Function(String) onCommand}) async {
    _initialized = await _speech.initialize();

    if (!_initialized) return;

    _speech.listen(
      onResult: (result) {
        if (result.finalResult) {
          onCommand(result.recognizedWords);
        }
      },
    );
  }

  void dispose() {
    if (!_initialized) return;
    try {
      _speech.stop();
    } catch (_) {
      // Ignore cleanup errors.
    }
    _initialized = false;
  }
}

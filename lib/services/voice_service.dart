import 'package:speech_to_text/speech_to_text.dart';

class VoiceService {
  final SpeechToText _speech = SpeechToText();

  Future<void> init({required Function(String) onCommand}) async {
    await _speech.initialize();

    _speech.listen(
      onResult: (result) {
        if (result.finalResult) {
          onCommand(result.recognizedWords);
        }
      },
    );

    
  }

  void dispose() {
      _speech.stop();
    }
}

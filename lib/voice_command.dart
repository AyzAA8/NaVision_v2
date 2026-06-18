import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:nav_vision/navigation.dart';
import 'camerareader.dart';
import 'texttospeech.dart';

class GeminiVoiceService {
  static final FlutterTts _tts = FlutterTts();
  static final stt.SpeechToText _speech = stt.SpeechToText();
  static bool _ttsInitialized = false;

  // Initialize TTS with better voice settings
  static Future<void> _initializeTts() async {
    if (_ttsInitialized) return;

    await _tts.setLanguage("en-US");
    await _tts.setSpeechRate(0.5); // 0.5 = normal speed, lower = slower
    await _tts.setVolume(1.0); // 1.0 = max volume
    await _tts.setPitch(1.0); // 1.0 = normal pitch

    // Try to set a more natural voice (varies by platform)
    if (Platform.isAndroid) {
      // Android voices
      await _tts.setVoice({"name": "en-us-x-iom-local", "locale": "en-US"});
      // Alternatives: "en-us-x-sfg#male_1-local", "en-us-x-tpf-local"
    } else if (Platform.isIOS) {
      // iOS voices - Samantha is a high-quality voice
      await _tts.setVoice({"name": "Samantha", "locale": "en-US"});
      // Alternatives: "Alex" (male), "Karen" (female), "Nicky" (female)
    }

    _ttsInitialized = true;
  }

  // Main method called from HomeScreen
  static Future<String?> listenForCommand() async {
    await _initializeTts();

    try {
      // Initialize speech recognition
      bool available = await _speech.initialize(
        onStatus: (status) => print('Speech status: $status'),
        onError: (error) => print('Speech error: $error'),
      );

      if (!available) {
        await _tts.speak("Sorry, speech recognition is not available");
        return null;
      }

      // Prompt user
      await _tts.speak("What would you like to do?");
      await Future.delayed(const Duration(milliseconds: 800));

      // Listen for command
      String spokenText = '';
      bool isListening = false;

      await _speech.listen(
        onResult: (result) {
          spokenText = result.recognizedWords;
          print('Listening... heard: $spokenText');
        },
        listenFor: const Duration(seconds: 10),
        pauseFor: const Duration(seconds: 2),
        cancelOnError: true,
        listenMode: stt.ListenMode.confirmation,
      );

      // Wait for speech to complete
      await Future.delayed(const Duration(seconds: 3));
      await _speech.stop();

      print('Final spoken text: $spokenText');

      if (spokenText.isEmpty) {
        await _tts.speak("I didn't hear anything");
        return null;
      }

      // Use Gemini to interpret the command
      final intent = await _classifyIntent(spokenText);

      print('Classified intent: $intent');

      if (intent != null) {
        await _tts.speak("Opening ${intent.replaceAll('_', ' ')}");
      }

      return intent;
    } catch (e) {
      print('Error in listenForCommand: $e');
      await _tts.speak("Sorry, something went wrong");
      return null;
    }
  }

  // Classify user intent using Gemini API
  static Future<String?> _classifyIntent(String spokenText) async {
    const apiKey = "AIzaSyB02L5wYH7mzx2BL0MgZGbS4UbVBgOxjug";
    const apiUrl =
        "https://generativelanguage.googleapis.com/v1/models/gemini-1.5-flash:generateContent?key=$apiKey";

    final prompt =
        '''
 Analyze this voice command and return ONLY ONE of these exact words:
- camera_text (if user wants to scan text, read from camera, or use camera)
- speech_to_text (if user wants to dictate, speak to text, or voice typing)
- text_to_speech (if user wants to hear text, read aloud, or listen to text)

Voice command: "$spokenText"

Return ONLY the exact string with underscores, nothing else.
''';

    try {
      print('Sending to Gemini API...');
      print('Prompt: $prompt');

      final res = await http.post(
        Uri.parse(apiUrl),
        headers: {"Content-Type": "application/json"},
        body: jsonEncode({
          "contents": [
            {
              "parts": [
                {"text": prompt},
              ],
            },
          ],
        }),
      );

      print('API Status Code: ${res.statusCode}');
      print('API Response: ${res.body}');

      if (res.statusCode != 200) {
        print('API Error: ${res.statusCode} - ${res.body}');
        // Fallback to keyword matching
        return _fallbackClassification(spokenText);
      }

      final jsonResponse = jsonDecode(res.body);
      String rawChoice =
          jsonResponse['candidates']?[0]?['content']?['parts']?[0]?['text']
              ?.trim() ??
          "";

      print('Raw Gemini response: "$rawChoice"');

      // Clean up the response - remove any markdown, quotes, or extra text
      String choice = rawChoice
          .toLowerCase()
          .replaceAll('```', '')
          .replaceAll('`', '')
          .replaceAll('"', '')
          .replaceAll("'", '')
          .trim();

      print('Cleaned response: "$choice"');

      // Match the intent - check more specific patterns first
      if (choice.contains("camera_text") || choice.contains("camera")) {
        return "camera_text";
      } else if (choice.contains("speech_to_text") ||
          choice.contains("speech to text") ||
          (choice.contains("speech") && !choice.contains("text_to_speech"))) {
        return "speech_to_text";
      } else if (choice.contains("text_to_speech") ||
          choice.contains("text to speech")) {
        return "text_to_speech";
      }

      // If Gemini didn't give clear answer, use fallback
      print('Unclear Gemini response, using fallback classification');
      return _fallbackClassification(spokenText);
    } catch (e) {
      print('Error classifying intent: $e');
      return _fallbackClassification(spokenText);
    }
  }

  // Fallback keyword-based classification if Gemini fails
  static String _fallbackClassification(String spokenText) {
    String lower = spokenText.toLowerCase();

    print('Using fallback classification for: "$lower"');

    // Camera keywords
    if (lower.contains('camera') ||
        lower.contains('scan') ||
        lower.contains('photo') ||
        lower.contains('picture') ||
        lower.contains('read from')) {
      return "camera_text";
    }

    // Speech to text keywords - check these BEFORE text to speech
    if (lower.contains('speech to text') ||
        lower.contains('speak to text') ||
        lower.contains('voice to text') ||
        lower.contains('dictate') ||
        lower.contains('transcribe') ||
        lower.contains('type with voice') ||
        (lower.contains('speech') &&
            lower.contains('text') &&
            lower.indexOf('speech') < lower.indexOf('text'))) {
      return "speech_to_text";
    }

    // Text to speech keywords (default)
    return "text_to_speech";
  }
}

// Alternative: Stateful widget version for testing
class VoiceNavListener extends StatefulWidget {
  const VoiceNavListener({super.key});

  @override
  State<VoiceNavListener> createState() => _VoiceNavListenerState();
}

class _VoiceNavListenerState extends State<VoiceNavListener> {
  bool isProcessing = false;
  final FlutterTts _tts = FlutterTts();
  final stt.SpeechToText _speech = stt.SpeechToText();
  String _status = "Tap to start listening";
  String _spokenText = '';
  bool _isInitialized = false;

  @override
  void initState() {
    super.initState();
    _initializeSpeech();
    _initializeTts();
  }

  Future<void> _initializeTts() async {
    await _tts.setLanguage("en-US");
    await _tts.setSpeechRate(0.5); // Normal speed
    await _tts.setVolume(1.0);
    await _tts.setPitch(1.0);

    // Set a more natural voice
    if (Platform.isAndroid) {
      await _tts.setVoice({
        "name": "en-us-x-sfg#female_1-local",
        "locale": "en-US",
      });
    } else if (Platform.isIOS) {
      await _tts.setVoice({"name": "Samantha", "locale": "en-US"});
    }
  }

  Future<void> _initializeSpeech() async {
    _isInitialized = await _speech.initialize(
      onStatus: (status) {
        print('Speech status: $status');
        if (mounted) {
          setState(() => _status = 'Status: $status');
        }
      },
      onError: (error) {
        print('Speech error: ${error.errorMsg}');
        if (mounted) {
          setState(() => _status = 'Error: ${error.errorMsg}');
        }
      },
    );
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _startListening() async {
    if (!_isInitialized) {
      await _tts.speak("Speech recognition not available");
      return;
    }

    setState(() {
      isProcessing = true;
      _status = "Listening...";
      _spokenText = '';
    });

    await _tts.speak("Say your command now");
    await Future.delayed(const Duration(milliseconds: 500));

    await _speech.listen(
      onResult: (result) {
        if (mounted) {
          setState(() {
            _spokenText = result.recognizedWords;
            _status = "Heard: $_spokenText";
          });
        }
        print('Recognized: $_spokenText');
      },
      listenFor: const Duration(seconds: 4),
      pauseFor: const Duration(seconds: 2),
      cancelOnError: true,
      listenMode: stt.ListenMode.confirmation,
    );

    // Wait for speech to complete
    await Future.delayed(const Duration(seconds: 3));
    await _speech.stop();

    print('Final text: $_spokenText');

    if (_spokenText.isEmpty) {
      await _tts.speak("I didn't hear anything");
      setState(() {
        isProcessing = false;
        _status = "No input detected";
      });
      return;
    }

    // Process the command
    await _processCommand(_spokenText);
  }

  Future<void> _processCommand(String spoken) async {
    if (!mounted) return;

    setState(() => _status = "Processing: $spoken");

    const apiKey = "AIzaSyB02L5wYH7mzx2BL0MgZGbS4UbVBgOxjug";
    const apiUrl =
        "https://generativelanguage.googleapis.com/v1/models/gemini-1.5-flash:generateContent?key=$apiKey";

    final prompt =
        '''
Analyze this voice command and return ONLY ONE of these exact words:
- camera_text
- speech_to_text  
- text_to_speech

Voice command: "$spoken"

Return only one of those three options, nothing else.
''';

    try {
      print('Calling Gemini API...');

      final res = await http.post(
        Uri.parse(apiUrl),
        headers: {"Content-Type": "application/json"},
        body: jsonEncode({
          "contents": [
            {
              "parts": [
                {"text": prompt},
              ],
            },
          ],
        }),
      );

      print('Response code: ${res.statusCode}');
      print('Response body: ${res.body}');

      if (res.statusCode != 200) {
        throw Exception('API Error: ${res.statusCode}');
      }

      final jsonResponse = jsonDecode(res.body);
      String rawChoice =
          jsonResponse['candidates']?[0]?['content']?['parts']?[0]?['text']
              ?.trim() ??
          "";

      print('Gemini raw response: "$rawChoice"');

      String choice = rawChoice
          .toLowerCase()
          .replaceAll('```', '')
          .replaceAll('`', '')
          .replaceAll('"', '')
          .replaceAll("'", '')
          .trim();

      print('Cleaned response: "$choice"');

      // Navigate based on intent
      if (!mounted) return;

      Widget? destination;

      if (choice.contains("camera")) {
        print('Navigating to Camera');
        destination = const CameraReaderScreen();
      } else if (choice.contains("speech_to_text") ||
          choice.contains("speech to text") ||
          (choice.contains("speech") &&
              !choice.contains("text_to_speech") &&
              !choice.contains("to speech"))) {
        print('Navigating to Speech to Text');
        destination = const SpeechPage();
      } else {
        print('Navigating to Text to Speech (default)');
        destination = const TextPage();
      }

      if (destination != null) {
        await _tts.speak("Opening screen");
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => destination!),
        );
      }
    } catch (e) {
      print('Error in _processCommand: $e');
      await _tts.speak("Sorry, I couldn't process that");
      if (mounted) {
        setState(() => _status = "Error: $e");
      }
    }

    if (mounted) {
      setState(() => isProcessing = false);
    }
  }

  @override
  void dispose() {
    _tts.stop();
    _speech.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("Voice Navigation"),
        backgroundColor: Colors.deepPurple,
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.deepPurple.shade900, Colors.purple.shade700],
          ),
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  isProcessing ? Icons.mic : Icons.mic_none,
                  size: 100,
                  color: Colors.white,
                ),
                const SizedBox(height: 32),
                Text(
                  _status,
                  style: const TextStyle(
                    fontSize: 20,
                    color: Colors.white,
                    fontWeight: FontWeight.w500,
                  ),
                  textAlign: TextAlign.center,
                ),
                if (_spokenText.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      'You said: "$_spokenText"',
                      style: const TextStyle(
                        fontSize: 16,
                        color: Colors.white70,
                        fontStyle: FontStyle.italic,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
                const SizedBox(height: 48),
                if (isProcessing)
                  const CircularProgressIndicator(
                    valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                  )
                else
                  ElevatedButton.icon(
                    onPressed: _isInitialized ? _startListening : null,
                    icon: const Icon(Icons.mic, size: 24),
                    label: const Text("Start Listening"),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 32,
                        vertical: 16,
                      ),
                      textStyle: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                const SizedBox(height: 24),
                const Text(
                  'Try saying:\n"Open camera"\n"Speech to text"\n"Read text to me"',
                  style: TextStyle(fontSize: 14, color: Colors.white60),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

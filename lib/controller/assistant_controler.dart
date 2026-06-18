import 'dart:typed_data';
import 'package:image/image.dart' as img;
import '../../services/camera_service.dart';
import '../services/gemma_service.dart';
import '../../services/tts_service.dart';
import '../../services/voice_service.dart';

class AssistantController {
  final VoiceService _voice = VoiceService();
  final CameraService _camera = CameraService();
  final GemmaService _gemma = GemmaService();
  final TTSService _tts = TTSService();

  bool _isInitialized = false;

  Future<void> init() async {
    if (_isInitialized) return;
    await _camera.init();
    await _gemma.init(); // let it throw — HomeScreen will catch and show it
    await _voice.init(onCommand: _handleCommand);
    _isInitialized = true;
  }

  Future<Uint8List> _prepareImageBytes(Uint8List rawBytes) async {
    final img.Image? decoded = img.decodeImage(rawBytes);
    if (decoded == null) throw Exception('Failed to decode image.');

    final img.Image resized = img.copyResize(
      decoded,
      width: 512,
      height: 512,
      interpolation: img.Interpolation.linear,
    );

    return Uint8List.fromList(img.encodeJpg(resized, quality: 85));
  }

  void _handleCommand(String command) async {
    final cmd = command.toLowerCase();
    if (cmd.contains('explain') || cmd.contains('describe')) {
      await _describeScene();
    } else if (cmd.contains('obstacle')) {
      await _describeObstacles();
    }
  }

  /// Called by HomeScreen with gallery image bytes
  Future<String> describeImage(Uint8List imageBytes) async {
    _ensureReady();
    final prepared = await _prepareImageBytes(imageBytes);
    // Let errors throw — HomeScreen handles display
    return await _gemma.generateCaption(
      prepared,
      prompt:
          'Describe the surroundings clearly for a blind person. Be concise and practical.',
    );
  }

  Future<void> describeScene() => _describeScene();

  Future<void> _describeScene() async {
    if (!_gemma.isInitialized) {
      await _tts.speak('Model is not ready. Please check Ollama is running.');
      return;
    }
    final rawBytes = await _camera.captureFrame();
    final imageBytes = await _prepareImageBytes(rawBytes);
    final caption = await _gemma.generateCaption(
      imageBytes,
      prompt:
          'Describe the surroundings clearly for a blind person. Be concise and practical.',
    );
    await _tts.speak(caption);
  }

  Future<void> _describeObstacles() async {
    if (!_gemma.isInitialized) {
      await _tts.speak('Model is not ready. Please check Ollama is running.');
      return;
    }
    final rawBytes = await _camera.captureFrame();
    final imageBytes = await _prepareImageBytes(rawBytes);
    final caption = await _gemma.generateCaption(
      imageBytes,
      prompt:
          'List any obstacles directly in front of the user. Be brief and specific.',
    );
    await _tts.speak(caption);
  }

  void _ensureReady() {
    if (!_isInitialized) throw Exception('Controller not initialized.');
  }

  void dispose() {
    try {
      _voice.dispose();
    } catch (e) {
      print('AssistantController voice dispose error: $e');
    }

    try {
      _camera.dispose();
    } catch (e) {
      print('AssistantController camera dispose error: $e');
    }

    try {
      _gemma.dispose();
    } catch (e) {
      print('AssistantController gemma dispose error: $e');
    }

    try {
      _tts.dispose();
    } catch (e) {
      print('AssistantController tts dispose error: $e');
    }
  }
}

import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:image_picker/image_picker.dart';
import '../../services/gemma_service.dart';

class TextPage extends StatefulWidget {
  const TextPage({super.key});

  @override
  State<TextPage> createState() => _TextPageState();
}

class _TextPageState extends State<TextPage> {
  final FlutterTts tts = FlutterTts();
  final ImagePicker _picker = ImagePicker();
  final GemmaService _gemma = GemmaService();

  CameraController? _cameraController;
  bool _isCameraReady = false;
  bool _isProcessing = false;
  String _extractedText = '';

  static const _ocrPrompt =
      'You are an OCR engine. Extract every word of text visible in this image exactly as written. Return only the text, nothing else.';

  @override
  void initState() {
    super.initState();
    _initAll();
  }

  Future<void> _initAll() async {
    await _initGemma();
    await _initCamera();
  }

  Future<void> _initGemma() async {
    try {
      await _gemma.init();
    } catch (e) {
      debugPrint('Gemma init error: $e');
    }
  }

  Future<void> _initCamera() async {
    try {
      final cameras = await availableCameras();
      final back = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      _cameraController = CameraController(
        back,
        ResolutionPreset.medium,
        enableAudio: false,
      );
      await _cameraController!.initialize();
      if (mounted) setState(() => _isCameraReady = true);
    } catch (e) {
      debugPrint('Camera init error: $e');
    }
  }

  Future<String> _processImage(Uint8List rawBytes) async {
    final compressed = await FlutterImageCompress.compressWithList(
      rawBytes,
      minWidth: 224,
      minHeight: 224,
      quality: 40,
      format: CompressFormat.jpeg,
    );
    return await _gemma.generateCaption(
      Uint8List.fromList(compressed),
      prompt: _ocrPrompt,
    );
  }

  Future<void> _captureAndReadText() async {
    if (_isProcessing ||
        _cameraController == null ||
        !_cameraController!.value.isInitialized)
      return;

    setState(() {
      _isProcessing = true;
      _extractedText = 'Reading text...';
    });

    try {
      final XFile imageFile = await _cameraController!.takePicture();
      final rawBytes = await imageFile.readAsBytes();
      final result = await _processImage(rawBytes);

      if (mounted) {
        setState(() => _extractedText = result);
        await tts.speak(result);
      }
    } catch (e) {
      if (mounted) setState(() => _extractedText = 'Error: $e');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _pickAndReadText() async {
    final XFile? image = await _picker.pickImage(source: ImageSource.gallery);
    if (image == null) return;

    setState(() {
      _isProcessing = true;
      _extractedText = 'Reading text...';
    });

    try {
      final rawBytes = await image.readAsBytes();
      final result = await _processImage(rawBytes);

      if (mounted) {
        setState(() => _extractedText = result);
        await tts.speak(result);
      }
    } catch (e) {
      if (mounted) setState(() => _extractedText = 'Error: $e');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _stop() async => await tts.stop();

  @override
  void dispose() {
    _cameraController?.dispose();
    tts.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172B),
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: const Text(
          'Text Reader',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
        ),
        // Gallery icon in top-right corner
        actions: [
          IconButton(
            icon: const Icon(Icons.photo_library, color: Colors.white),
            tooltip: 'Pick from gallery',
            onPressed: _isProcessing ? null : _pickAndReadText,
          ),
        ],
      ),
      body: Stack(
        children: [
          // Full screen camera preview
          if (_isCameraReady)
            SizedBox.expand(child: CameraPreview(_cameraController!))
          else
            const Center(child: CircularProgressIndicator(color: Colors.white)),

          // Dark gradient at bottom for readability
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: 280,
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    const Color(0xFF0F172B).withOpacity(0.85),
                    const Color(0xFF0F172B),
                  ],
                ),
              ),
            ),
          ),

          // Extracted text result
          if (_extractedText.isNotEmpty)
            Positioned(
              bottom: 140,
              left: 20,
              right: 20,
              child: Container(
                constraints: const BoxConstraints(maxHeight: 160),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF1E293B).withOpacity(0.9),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white.withOpacity(0.1)),
                ),
                child: SingleChildScrollView(
                  child: Text(
                    _extractedText,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
            ),

          // Bottom controls
          Positioned(
            bottom: 40,
            left: 0,
            right: 0,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // Stop TTS button
                if (_extractedText.isNotEmpty)
                  GestureDetector(
                    onTap: _stop,
                    child: Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withOpacity(0.2),
                        ),
                      ),
                      child: const Icon(
                        Icons.stop,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                  ),

                if (_extractedText.isNotEmpty) const SizedBox(width: 24),

                // Main capture button
                GestureDetector(
                  onTap: _isProcessing ? null : _captureAndReadText,
                  child: Container(
                    width: 72,
                    height: 72,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        colors: _isProcessing
                            ? [Colors.grey.shade700, Colors.grey.shade800]
                            : [
                                const Color(0xFF1E3A8A),
                                const Color(0xFF162456),
                              ],
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF1E3A8A).withOpacity(0.4),
                          blurRadius: 16,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: _isProcessing
                        ? const Center(
                            child: SizedBox(
                              width: 26,
                              height: 26,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2.5,
                              ),
                            ),
                          )
                        : const Icon(
                            Icons.document_scanner,
                            color: Colors.white,
                            size: 30,
                          ),
                  ),
                ),

                if (_extractedText.isNotEmpty) const SizedBox(width: 24),

                // Speak again button
                if (_extractedText.isNotEmpty)
                  GestureDetector(
                    onTap: () => tts.speak(_extractedText),
                    child: Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E293B),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withOpacity(0.2),
                        ),
                      ),
                      child: const Icon(
                        Icons.volume_up,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

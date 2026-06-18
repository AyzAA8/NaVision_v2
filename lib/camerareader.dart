import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';

import '../../controller/assistant_controler.dart';
import '../services/tts_service.dart';

class CameraReaderScreen extends StatefulWidget {
  const CameraReaderScreen({super.key});

  @override
  State<CameraReaderScreen> createState() => _CameraReaderScreenState();
}

class _CameraReaderScreenState extends State<CameraReaderScreen> {
  CameraController? _cameraController;
  final AssistantController _controller = AssistantController();
  final TTSService _ttsService = TTSService();

  bool _isLoading = true;
  bool _isProcessing = false;
  String _caption = '';

  @override
  void initState() {
    super.initState();
    _initAll();
  }

  Future<void> _initAll() async {
    try {
      await _controller.init();
      await _ttsService.init();
      await _initializeCamera();
    } catch (e) {
      debugPrint('Init error: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _initializeCamera() async {
    try {
      final cameras = await availableCameras();
      final backCamera = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );

      _cameraController = CameraController(
        backCamera,
        ResolutionPreset.low,
        enableAudio: false,
      );

      await _cameraController!.initialize();
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('Camera error: $e');
    }
  }

  Future<void> _captureAndDescribe() async {
    if (_isProcessing ||
        _cameraController == null ||
        !_cameraController!.value.isInitialized)
      return;

    setState(() {
      _isProcessing = true;
      _caption = 'Capturing...';
    });

    try {
      final XFile imageFile = await _cameraController!.takePicture();
      final rawBytes = await imageFile.readAsBytes();

      final compressed = await FlutterImageCompress.compressWithList(
        rawBytes,
        minWidth: 224,
        minHeight: 224,
        quality: 40,
        format: CompressFormat.jpeg,
      );

      if (!mounted) return;
      setState(() => _caption = 'Generating caption...');

      final result = await _controller.describeImage(
        Uint8List.fromList(compressed),
      );

      if (mounted) {
        setState(() => _caption = result);
        await _ttsService.speak(result);
      }
    } catch (e) {
      if (mounted) setState(() => _caption = 'Error: $e');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  @override
  void dispose() {
    try {
      _ttsService.stop();
      _cameraController?.dispose();
      _cameraController = null;
      _ttsService.dispose();
      _controller.dispose();
    } catch (e) {
      debugPrint('Error during dispose: $e');
    }

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172B),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172B),
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () {
            if (!mounted) return;

            Navigator.of(context).pop();
          },
        ),
        title: const Text(
          'Scene Description',
          style: TextStyle(color: Colors.white),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : Stack(
              children: [
                // Camera Preview
                if (_cameraController?.value.isInitialized ?? false)
                  SizedBox.expand(child: CameraPreview(_cameraController!))
                else
                  const Center(
                    child: Text(
                      'Camera unavailable',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),

                // Caption Box
                if (_caption.isNotEmpty)
                  Positioned(
                    top: 20,
                    left: 20,
                    right: 20,
                    child: Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(18),
                        gradient: LinearGradient(
                          colors: [
                            const Color(0xFF162456).withOpacity(0.7),
                            const Color(0xFF0F172B).withOpacity(0.6),
                          ],
                        ),
                      ),
                      child: Text(
                        _caption,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                        ),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),

                // Capture Button
                Positioned(
                  bottom: 40,
                  left: 20,
                  right: 20,
                  child: GestureDetector(
                    onTap: _isProcessing ? null : _captureAndDescribe,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        vertical: 16,
                        horizontal: 30,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(40),
                        gradient: LinearGradient(
                          colors: _isProcessing
                              ? [Colors.grey.shade700, Colors.grey.shade800]
                              : [
                                  const Color(0xFF1E3A8A),
                                  const Color(0xFF162456),
                                ],
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _isProcessing
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(
                                  Icons.camera_alt,
                                  color: Colors.white,
                                ),
                          const SizedBox(width: 10),
                          Text(
                            _isProcessing
                                ? 'Processing...'
                                : 'Take Picture of Scene',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

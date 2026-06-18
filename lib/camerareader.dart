import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:permission_handler/permission_handler.dart';

import 'services/gemma_service.dart';
import 'services/voice_agent_service.dart';

class CameraReaderScreen extends StatefulWidget {
  final VoiceAgentService? voiceAgent;

  const CameraReaderScreen({super.key, this.voiceAgent});

  @override
  State<CameraReaderScreen> createState() => CameraReaderScreenState();
}

class CameraReaderScreenState extends State<CameraReaderScreen> {
  CameraController? _cameraController;
  final GemmaService _gemma = GemmaService();

  bool _isLoading = true;
  bool _isProcessing = false;
  bool _hasCameraPermission = false;
  String _caption = '';
  String? _cameraError;

  @override
  void initState() {
    super.initState();
    _initAll();
  }

  Future<void> _initAll() async {
    String? cameraError;

    try {
      if (await _requestCameraPermission()) {
        _hasCameraPermission = true;
        await _initializeCamera();
      } else {
        cameraError =
            'Camera permission denied. Please allow camera access and try again.';
      }
    } catch (e) {
      cameraError = e.toString();
      debugPrint('Camera init error: $e');
    }

    try {
      await _gemma.init();
    } catch (e) {
      debugPrint('Gemma init error: $e');
    }

    if (mounted) {
      setState(() {
        _isLoading = false;
        _cameraError = cameraError;
      });
    }
  }

  Future<bool> _requestCameraPermission() async {
    final status = await Permission.camera.status;
    if (status.isGranted) {
      return true;
    }

    final result = await Permission.camera.request();
    return result.isGranted;
  }

  void _retryInit() {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _cameraError = null;
      _caption = '';
    });
    _initAll();
  }

  Future<void> _initializeCamera() async {
    final cameras = await availableCameras();
    if (cameras.isEmpty) {
      throw Exception('No cameras available');
    }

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
  }

  /// Entry point for the voice agent: it tells us to capture right now via
  /// the `capture_scene` agent_command, routed here through a GlobalKey by
  /// HomeScreen (since this screen lives on a pushed route the agent has no
  /// other handle to).
  Future<void> captureForAgent() => _captureAndDescribe();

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

      final result = await _gemma.generateCaption(
        Uint8List.fromList(compressed),
        prompt:
            'Describe the surroundings for a blind person in exactly one sentence, '
            '15 to 25 words. Mention only what matters most: nearby obstacles, people, '
            'or the general layout. Skip colors, lighting, and minor background details.',
        maxTokens: 70,
      );

      if (mounted) {
        setState(() => _caption = result);
      }
      // Narration goes through the LiveKit agent only — no local TTS, to
      // avoid two voices speaking the same caption at once.
      await widget.voiceAgent?.sendSceneDescription(result);
    } catch (e) {
      if (mounted) setState(() => _caption = 'Error: $e');
      await widget.voiceAgent?.sendModuleError(e.toString());
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  @override
  void dispose() {
    try {
      _cameraController?.dispose();
      _cameraController = null;
      _gemma.dispose();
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
          : _cameraError != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Camera unavailable: $_cameraError',
                      style: const TextStyle(color: Colors.white),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton(
                      onPressed: _retryInit,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF1E3A8A),
                      ),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            )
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

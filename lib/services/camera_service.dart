import 'package:camera/camera.dart';
import 'dart:typed_data';

class CameraService {
  CameraController? _controller;
  bool _initialized = false;

  Future<void> init() async {
    final cameras = await availableCameras();
    _controller = CameraController(cameras.first, ResolutionPreset.medium);
    await _controller!.initialize();
    _initialized = true;
  }

  void dispose() {
    if (_controller != null) {
      try {
        _controller!.dispose();
      } catch (_) {
        // Ignore dispose failures for partially initialized controller.
      }
      _controller = null;
    }
    _initialized = false;
  }

  Future<Uint8List> captureFrame() async {
    if (!_initialized ||
        _controller == null ||
        !_controller!.value.isInitialized) {
      throw Exception('CameraService is not initialized.');
    }

    final file = await _controller!.takePicture();
    return await file.readAsBytes();
  }
}

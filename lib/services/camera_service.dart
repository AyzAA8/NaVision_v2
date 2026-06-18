import 'package:camera/camera.dart';
import 'dart:typed_data';

class CameraService {
  late CameraController _controller;

  Future<void> init() async {
    final cameras = await availableCameras();
    _controller = CameraController(cameras.first, ResolutionPreset.medium);
    await _controller.initialize();
  }

  void dispose() {
    _controller.dispose();
  }

  Future<Uint8List> captureFrame() async {
    final file = await _controller.takePicture();
    return await file.readAsBytes();
  }
}

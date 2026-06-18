import 'dart:typed_data';
import 'package:camera/camera.dart';
import 'package:tflite_flutter/tflite_flutter.dart';
import 'package:image/image.dart' as img;
import '../models/detection.dart';

class DetectorService {
  Interpreter? _interpreter;
  static const int inputSize = 640;
  static const double confThreshold = 0.5;

  // Update these with your model's actual class names
  static const List<String> classNames = [
    'person', 'bicycle', 'car', 'motorcycle', 'bus',
    'truck', 'chair', 'dining table', 'door', 'stairs',
    // add all your custom trained classes here
  ];

  Future<void> init() async {
    final options = InterpreterOptions()..threads = 4;
    _interpreter = await Interpreter.fromAsset(
      'model_int8.tflite',
      options: options,
    );
  }

  Future<List<Detection>> detect(CameraImage cameraImage) async {
    if (_interpreter == null) return [];

    // Convert CameraImage to RGB image
    final image = _convertCameraImage(cameraImage);
    if (image == null) return [];

    // Resize to 640x640
    final resized = img.copyResize(image, width: inputSize, height: inputSize);

    // Normalise pixels to 0-1 float
    final input = _imageToFloat32(resized);

    // Output shape: [1, 84, 8400] for YOLOv8n with 80 classes
    // Adjust second dim to (4 + num_classes) for custom models
    final outputShape = _interpreter!.getOutputTensor(0).shape;
    final output = List.generate(
      outputShape[0],
      (_) => List.generate(
        outputShape[1],
        (_) => List.filled(outputShape[2], 0.0),
      ),
    );

    _interpreter!.run(input, output);
    return _parseOutput(output[0], image.width, image.height);
  }

  List<Detection> _parseOutput(
      List<List<double>> output, int imgW, int imgH) {
    final detections = <Detection>[];
    final numDetections = output[0].length; // 8400

    for (int i = 0; i < numDetections; i++) {
      // Find max class confidence
      double maxConf = 0;
      int classId = 0;
      for (int c = 4; c < output.length; c++) {
        if (output[c][i] > maxConf) {
          maxConf = output[c][i];
          classId = c - 4;
        }
      }

      if (maxConf < confThreshold) continue;
      if (classId >= classNames.length) continue;

      // YOLOv8 outputs cx, cy, w, h (normalised)
      final cx = output[0][i];
      final cy = output[1][i];
      final w = output[2][i];
      final h = output[3][i];

      final x1 = (cx - w / 2).clamp(0.0, 1.0);
      final y1 = (cy - h / 2).clamp(0.0, 1.0);
      final x2 = (cx + w / 2).clamp(0.0, 1.0);
      final y2 = (cy + h / 2).clamp(0.0, 1.0);

      detections.add(Detection(
        label: classNames[classId],
        confidence: maxConf,
        box: [x1, y1, x2, y2],
      ));
    }

    return detections;
  }

  img.Image? _convertCameraImage(CameraImage cameraImage) {
    try {
      if (cameraImage.format.group == ImageFormatGroup.yuv420) {
        return _convertYUV420(cameraImage);
      } else if (cameraImage.format.group == ImageFormatGroup.bgra8888) {
        return img.Image.fromBytes(
          width: cameraImage.width,
          height: cameraImage.height,
          bytes: cameraImage.planes[0].bytes.buffer,
          order: img.ChannelOrder.bgra,
        );
      }
    } catch (e) {
      return null;
    }
    return null;
  }

  img.Image _convertYUV420(CameraImage cameraImage) {
    final width = cameraImage.width;
    final height = cameraImage.height;
    final yPlane = cameraImage.planes[0].bytes;
    final uPlane = cameraImage.planes[1].bytes;
    final vPlane = cameraImage.planes[2].bytes;
    final uvRowStride = cameraImage.planes[1].bytesPerRow;
    final uvPixelStride = cameraImage.planes[1].bytesPerPixel!;

    final image = img.Image(width: width, height: height);

    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        final yVal = yPlane[y * width + x];
        final uvIndex =
            uvPixelStride * (x ~/ 2) + uvRowStride * (y ~/ 2);
        final uVal = uPlane[uvIndex];
        final vVal = vPlane[uvIndex];

        final r = (yVal + 1.402 * (vVal - 128)).clamp(0, 255).toInt();
        final g = (yVal - 0.344136 * (uVal - 128) - 0.714136 * (vVal - 128))
            .clamp(0, 255)
            .toInt();
        final b = (yVal + 1.772 * (uVal - 128)).clamp(0, 255).toInt();

        image.setPixelRgb(x, y, r, g, b);
      }
    }
    return image;
  }

  List<List<List<List<double>>>> _imageToFloat32(img.Image image) {
    return List.generate(1, (_) =>
      List.generate(inputSize, (y) =>
        List.generate(inputSize, (x) {
          final pixel = image.getPixel(x, y);
          return [
            pixel.r / 255.0,
            pixel.g / 255.0,
            pixel.b / 255.0,
          ];
        })
      )
    );
  }

  void dispose() => _interpreter?.close();
}
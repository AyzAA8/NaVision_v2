import 'dart:async';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import '../services/websocket_service.dart';
import '../services/voice_agent_service.dart';

class SpeechPage extends StatefulWidget {
  final VoiceAgentService? voiceAgent;

  const SpeechPage({super.key, this.voiceAgent});

  @override
  State<SpeechPage> createState() => _SpeechPageState();
}

class _SpeechPageState extends State<SpeechPage> with WidgetsBindingObserver {
  CameraController? _controller;

  final WebSocketService _ws = WebSocketService();

  List<CameraDescription> _cameras = [];

  bool _isScanning = false;
  bool _cameraReady = false;
  bool _serverConnected = false;

  String _alertLabel = '';
  String _alertLevel = '';
  double _alertDistance = 0;
  String _alertDirection = '';
  bool _alertIsDoor = false;
  String _statusText = 'Press play to start scanning';

  DateTime _lastFrameSent = DateTime.now();
  static const int _frameIntervalMs = 1200;
  bool _isProcessingFrame = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  Future<void> _initCamera() async {
    try {
      debugPrint("1. Entering initCamera");

      _cameras = await availableCameras();
      debugPrint("2. Cameras found: ${_cameras.length}");
      if (_cameras.isEmpty) {
        throw Exception("No cameras found");
      }

      _controller = CameraController(
        _cameras.first,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );

      debugPrint("3. Controller created");

      await _controller!.initialize();

      debugPrint("4. Camera initialized");

      if (!mounted) return;

      setState(() {
        _cameraReady = true;
      });
    } catch (e, s) {
      debugPrint("CAMERA ERROR: $e");
      debugPrint("$s");
    }
  }

  Future<void> _init() async {
    _ws.onConnectionChange = (connected) {
      if (mounted) setState(() => _serverConnected = connected);
    };

    _ws.onAlert = (alert) {
      if (alert['clear'] == true) {
        if (mounted) {
          setState(() {
            _alertLabel = '';
            _alertLevel = '';
            _alertDirection = '';
            _alertIsDoor = false;
            _statusText = "Path clear";
          });
        }
        return;
      }

      final label = (alert['label'] as String?) ?? '';
      final level = (alert['level'] as String?) ?? 'warning';
      final distance = (alert['distance'] as num?)?.toDouble() ?? 0.0;
      final direction = (alert['direction'] as String?) ?? '';
      final isDoor = (alert['is_door'] as bool?) ?? false;
      // Server builds the full natural-language phrase including direction
      // and door-seeking guidance — use it directly.
      final spokenText = (alert['text'] as String?) ??
          (level == 'danger'
              ? 'Warning! $label ${distance.toStringAsFixed(1)} meters ahead'
              : '$label ${distance.toStringAsFixed(1)} meters ahead');

      widget.voiceAgent?.sendNavigationText(spokenText);

      if (mounted) {
        setState(() {
          _alertLabel = label;
          _alertLevel = level;
          _alertDistance = distance;
          _alertDirection = direction;
          _alertIsDoor = isDoor;
          _statusText = isDoor ? "Door detected" : "$label detected";
        });
      }

      Future.delayed(const Duration(seconds: 3), () {
        if (mounted) {
          setState(() {
            _alertLabel = '';
            _alertLevel = '';
            _alertDirection = '';
            _alertIsDoor = false;
          });
        }
      });
    };

    _ws.connect();

    await _initCamera();

    // Auto-start scanning — the voice agent already tells the user
    // "Navigation mode on, I'll guide you and warn you about obstacles" the
    // moment this screen opens, so narration has to actually start without
    // requiring a manual tap a blind user can't reliably find.
    if (_controller != null && _controller!.value.isInitialized) {
      await _controller!.startImageStream(_onFrame);
      if (mounted) {
        setState(() {
          _isScanning = true;
          _statusText = "Scanning started...";
        });
      }
    } else if (mounted) {
      setState(() {
        _isScanning = false;
        _statusText = "Press start to scan";
      });
    }
  }

  // 🎤 button now controls scanning
  void _toggleScan() async {
    if (_controller == null) return;

    if (!_isScanning) {
      await _controller!.startImageStream(_onFrame);

      if (mounted) {
        setState(() {
          _isScanning = true;
          _statusText = "Scanning started...";
        });
      }
    } else {
      await _controller!.stopImageStream();

      if (mounted) {
        setState(() {
          _isScanning = false;
          _statusText = "Scanning stopped";
        });
      }
    }
  }

  void _onFrame(CameraImage image) {
    final now = DateTime.now();

    if (now.difference(_lastFrameSent).inMilliseconds < _frameIntervalMs)
      return;
    if (_isProcessingFrame) return;
    if (_ws.waitingForResponse || !_ws.isConnected) return;

    _lastFrameSent = now;
    _isProcessingFrame = true;

    _processFrame(image);
  }

  Future<void> _processFrame(CameraImage image) async {
    try {
      final nv21 = await compute(_convertToNV21, image);
      if (nv21 != null) {
        _ws.sendFrame(nv21, image.width, image.height);
      }
    } catch (e) {
      debugPrint("Frame error: $e");
    } finally {
      _isProcessingFrame = false;
    }
  }

  static Uint8List? _convertToNV21(CameraImage image) {
    try {
      final width = image.width;
      final height = image.height;

      final nv21 = Uint8List(width * height + (width * height ~/ 2));

      int yIndex = 0;
      for (int i = 0; i < height; i++) {
        nv21.setRange(
          yIndex,
          yIndex + width,
          image.planes[0].bytes.sublist(
            i * image.planes[0].bytesPerRow,
            i * image.planes[0].bytesPerRow + width,
          ),
        );
        yIndex += width;
      }

      int uvIndex = width * height;
      for (int i = 0; i < height ~/ 2; i++) {
        for (int j = 0; j < width ~/ 2; j++) {
          final index =
              i * image.planes[1].bytesPerRow +
              j * image.planes[1].bytesPerPixel!;
          nv21[uvIndex++] = image.planes[2].bytes[index];
          nv21[uvIndex++] = image.planes[1].bytes[index];
        }
      }

      return nv21;
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    _ws.disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: _cameraReady && _controller != null
          ? _buildBody()
          : const Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(color: Colors.white),
                  SizedBox(height: 16),
                  Text(
                    'Starting camera...',
                    style: TextStyle(color: Colors.white60, fontSize: 14),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _buildBody() {
    return Stack(
      fit: StackFit.expand, // ← makes stack fill entire screen
      children: [
        // ── Live camera preview — fills entire screen ─────────────────
        // AspectRatio + FittedBox ensures it behaves like a video feed
        Center(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: _controller!.value.previewSize!.height,
              height: _controller!.value.previewSize!.width,
              child: CameraPreview(_controller!),
            ),
          ),
        ),

        // ── Dark gradient at top so status text is readable ───────────
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: Container(
            height: 120,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black54, Colors.transparent],
              ),
            ),
          ),
        ),

        // ── Status bar ────────────────────────────────────────────────
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                children: [
                  // Connection indicator dot
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 400),
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _serverConnected
                          ? Colors.greenAccent
                          : Colors.redAccent,
                      boxShadow: [
                        BoxShadow(
                          color: _serverConnected
                              ? Colors.greenAccent.withOpacity(0.5)
                              : Colors.redAccent.withOpacity(0.5),
                          blurRadius: 6,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _serverConnected
                        ? 'Live — scanning for obstacles'
                        : 'Connecting...',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        // ── Dark gradient at bottom ───────────────────────────────────
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          child: Container(
            height: 160,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Colors.black54, Colors.transparent],
              ),
            ),
          ),
        ),

        // ── Alert banner ──────────────────────────────────────────────
        // ── Bottom controls ─────────────────────────────────────────
        Positioned(
          bottom: 40,
          left: 20,
          right: 20,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Alert above button
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: _alertLabel.isNotEmpty
                    ? _buildAlertBanner()
                    : const SizedBox.shrink(),
              ),

              const SizedBox(height: 18),

              // Start / Stop scanning button
              GestureDetector(
                onTap: _toggleScan,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    vertical: 16,
                    horizontal: 30,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(40),
                    gradient: LinearGradient(
                      colors: _isScanning
                          ? [Colors.red.shade700, Colors.red.shade900]
                          : [const Color(0xFF1E3A8A), const Color(0xFF162456)],
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        _isScanning
                            ? Icons.stop_circle
                            : Icons.play_circle_fill,
                        color: Colors.white,
                        size: 28,
                      ),

                      const SizedBox(width: 10),

                      Text(
                        _isScanning ? 'Stop Scanning' : 'Start Scanning',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAlertBanner() {
    final isDoor = _alertIsDoor;
    final isDanger = _alertLevel == 'danger';
    final bannerColor = isDoor
        ? Colors.blue.shade700
        : isDanger
            ? Colors.red.shade700
            : Colors.orange.shade700;
    final glowColor = isDoor ? Colors.blue : isDanger ? Colors.red : Colors.orange;

    final dirLabel = _alertDirection.isNotEmpty && _alertDirection != 'straight'
        ? ' • ${_alertDirection.toUpperCase()}'
        : '';

    return Container(
      key: const ValueKey('alert'),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: BoxDecoration(
        color: bannerColor.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: glowColor.withValues(alpha: 0.4),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Icon(
            isDoor
                ? Icons.door_front_door_rounded
                : isDanger
                    ? Icons.warning_rounded
                    : Icons.info_rounded,
            color: Colors.white,
            size: 30,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${_alertLabel.toUpperCase()}$dirLabel',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 17,
                    letterSpacing: 0.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${_alertDistance.toStringAsFixed(1)} m'
                  '${_alertDirection == "straight" ? " ahead" : " — $_alertDirection"}',
                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildScanningBadge() {
    if (!_serverConnected) return const SizedBox.shrink(key: ValueKey('empty'));
    return Center(
      key: const ValueKey('scanning'),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.black45,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white12),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.radar, color: Colors.greenAccent, size: 16),
            SizedBox(width: 6),
            Text(
              'Scanning for obstacles...',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}

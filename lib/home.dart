import 'package:flutter/material.dart';
import 'package:nav_vision/camerareader.dart';
import 'package:nav_vision/navigation.dart';
import 'package:nav_vision/texttospeech.dart';
import 'services/voice_agent_service.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({Key? key}) : super(key: key);

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin {
  bool isConnected = false;
  bool isUserSpeaking = false; // mic-enabled state (push-to-talk)
  bool isAISpeaking = false;
  String _status = "Connecting...";

  late AnimationController _waveController;
  late AnimationController _pulseController;
  late VoiceAgentService _voiceAgent;

  // Track the active module route so go_home and relaunch logic can work
  // consistently across multiple module transitions.
  Route<dynamic>? _currentModuleRoute;
  bool _moduleScreenOpen = false;

  @override
  void initState() {
    super.initState();

    _waveController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat();

    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..repeat(reverse: true);

    _voiceAgent = VoiceAgentService(
      backendUrl: "http://192.168.18.209:8000",
      livekitUrl: "wss://navvision-7cc6ji3o.livekit.cloud",

      onConnectionChanged: (connected) {
        if (!mounted) return;
        setState(() {
          isConnected = connected;
          _status = connected ? "Tap microphone to speak" : "Connecting...";
        });
      },

      onMicChanged: (enabled) {
        if (!mounted) return;
        setState(() {
          isUserSpeaking = enabled;
          _status = enabled ? "Listening..." : "Tap microphone to speak";
        });
      },

      onGoHome: () {
        // Pop every pushed module screen back to Home. The room stays
        // connected — only the navigation stack changes.
        if (!mounted) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          try {
            Navigator.popUntil(context, (route) => route.isFirst);
          } catch (e) {
            print('go_home navigation error: $e');
          }
          _moduleScreenOpen = false;
        });
      },

      onLaunchModule: (module) {
        print("OPENING MODULE: $module");

        if (!mounted) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;

          final Widget screen;
          if (module == "navigation") {
            screen = SpeechPage();
          } else if (module == "scene") {
            screen = CameraReaderScreen();
          } else if (module == "ocr") {
            screen = TextPage();
          } else if (module == "voice_command") {
            // Voice command mode doesn't need its own screen — the agent is
            // just listening on Home. Nothing to push.
            return;
          } else {
            print("Unknown module requested: $module");
            return;
          }

          try {
            Navigator.popUntil(context, (route) => route.isFirst);
          } catch (e) {
            print('launch_module route clearance error: $e');
          }

          _moduleScreenOpen = true;
          Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => screen),
          ).then((_) {
            // Screen was popped (back button, stop button, or system back).
            _moduleScreenOpen = false;
          });
        });
      },

      onCaptureScene: () {
        print("Capture Scene");
      },

      onCaptureOcr: () {
        print("Capture OCR");
      },

      onRequestGps: () {
        print("GPS Requested");
        // TODO: fetch real device location and call
        // _voiceAgent.sendGpsLocation(lat, lng) here.
      },

      onMapsRoute: (destination, steps) {
        print("Maps route to $destination: $steps");
      },

      onStartMapsNavigation: (query) {
        print("Start maps navigation: $query");
      },
    );

    _connect();
  }

  Future<void> _connect() async {
    final ok = await _voiceAgent.connectSession();
    if (!ok && mounted) {
      setState(() {
        _status = "Couldn't connect — tap to retry";
      });
    }
  }

  Future<void> _toggleMic() async {
    if (!isConnected) {
      // Connection failed earlier (e.g. token fetch error) — retry it.
      await _connect();
      return;
    }
    await _voiceAgent.setMicEnabled(!isUserSpeaking);
  }

  @override
  void dispose() {
    _voiceAgent.endSession();

    _waveController.dispose();
    _pulseController.dispose();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF020618), Color(0xFF162456), Color(0xFF0F172B)],
            stops: [0.0, 0.5, 1.0],
          ),
        ),
        child: SafeArea(
          child: Stack(
            children: [
              // Top left - Text Reading shortcut
              Positioned(
                top: 20,
                left: 20,
                child: _CornerButton(
                  icon: Icons.text_fields,
                  onTap: () {
                    _voiceAgent.sendModuleStart("ocr");
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (context) => TextPage()),
                    );
                  },
                ),
              ),

              // Top right - Navigation shortcut
              Positioned(
                top: 20,
                right: 20,
                child: _CornerButton(
                  icon: Icons.navigation,
                  onTap: () {
                    _voiceAgent.sendModuleStart("navigation");
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (context) => SpeechPage()),
                    );
                  },
                ),
              ),

              // Bottom left - Scene description shortcut
              Positioned(
                bottom: 40,
                left: 20,
                child: _CornerButton(
                  icon: Icons.visibility,
                  onTap: () {
                    _voiceAgent.sendModuleStart("scene");
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => CameraReaderScreen(),
                      ),
                    );
                  },
                ),
              ),

              // Connection indicator, top center
              Positioned(
                top: 20,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black26,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isConnected ? Icons.cloud_done : Icons.cloud_off,
                          size: 14,
                          color: isConnected
                              ? Colors.greenAccent
                              : Colors.orangeAccent,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          isConnected ? "Connected" : "Offline",
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // Center - Microphone with animations
              Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    GestureDetector(
                      onTap: _toggleMic,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          if (isAISpeaking)
                            ...List.generate(4, (index) {
                              return AnimatedBuilder(
                                animation: _waveController,
                                builder: (context, child) {
                                  final delay = index * 0.2;
                                  final progress =
                                      (_waveController.value - delay).clamp(
                                        0.0,
                                        1.0,
                                      );
                                  return Container(
                                    width: 200 + (progress * 100 * (index + 1)),
                                    height:
                                        200 + (progress * 100 * (index + 1)),
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: const Color(
                                          0xFF2A3F5F,
                                        ).withOpacity(0.3 - (progress * 0.3)),
                                        width: 2,
                                      ),
                                    ),
                                  );
                                },
                              );
                            }),

                          if (isUserSpeaking)
                            ...List.generate(5, (index) {
                              return AnimatedBuilder(
                                animation: _waveController,
                                builder: (context, child) {
                                  final delay = index * 0.15;
                                  final progress =
                                      (_waveController.value - delay).clamp(
                                        0.0,
                                        1.0,
                                      );
                                  return Container(
                                    width: 220 + (progress * 120 * (index + 1)),
                                    height:
                                        220 + (progress * 120 * (index + 1)),
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.blue.shade400.withOpacity(
                                          0.5 - (progress * 0.5),
                                        ),
                                        width: 2,
                                      ),
                                    ),
                                  );
                                },
                              );
                            }),

                          Container(
                            width: 288,
                            height: 288,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: const LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [Color(0xFF314158), Color(0xFF0F172B)],
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Color(0xE6000000),
                                  offset: Offset(8, 8),
                                  blurRadius: 20,
                                ),
                                BoxShadow(
                                  color: Color(0x33475569),
                                  offset: Offset(-4, -4),
                                  blurRadius: 12,
                                ),
                                BoxShadow(
                                  color: Color(0x66000000),
                                  offset: Offset(3, 3),
                                  blurRadius: 8,
                                ),
                              ],
                            ),
                          ),

                          AnimatedBuilder(
                            animation: _pulseController,
                            builder: (context, child) {
                              return Container(
                                width: isUserSpeaking
                                    ? 240 + (_pulseController.value * 15)
                                    : 240,
                                height: isUserSpeaking
                                    ? 240 + (_pulseController.value * 15)
                                    : 240,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: isUserSpeaking
                                        ? [
                                            const Color(0xFF4A9EFF),
                                            const Color(0xFF2563EB),
                                            const Color(0xFF1E3A8A),
                                          ]
                                        : [
                                            const Color(0xFF0F172B),
                                            const Color(0xFF162456),
                                            const Color(0xFF020618),
                                          ],
                                    stops: const [0.3, 0.6, 1.0],
                                  ),
                                  boxShadow: isUserSpeaking
                                      ? [
                                          BoxShadow(
                                            color: Colors.blue.withOpacity(0.6),
                                            blurRadius: 40,
                                            spreadRadius: 5,
                                          ),
                                        ]
                                      : [
                                          BoxShadow(
                                            color: Color(0xE6000000),
                                            offset: Offset(12, 12),
                                            blurRadius: 24,
                                          ),
                                          BoxShadow(
                                            color: Color(0x332563EB),
                                            offset: Offset(-12, -12),
                                            blurRadius: 24,
                                          ),
                                          BoxShadow(
                                            color: Color(0x66000000),
                                            offset: Offset(0, 0),
                                            blurRadius: 40,
                                          ),
                                        ],
                                ),
                                child: Icon(
                                  isUserSpeaking ? Icons.mic : Icons.mic_none,
                                  color: isUserSpeaking
                                      ? Colors.white
                                      : const Color(0xFF2A4A6F),
                                  size: 90,
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 60),

                    Text(
                      _status,
                      style: const TextStyle(
                        fontSize: 18,
                        color: Colors.white70,
                        fontWeight: FontWeight.w500,
                      ),
                      textAlign: TextAlign.center,
                    ),

                    const SizedBox(height: 16),

                    Text(
                      'Say: "Navigation", "Scene description", or "Read text"',
                      style: TextStyle(
                        fontSize: 14,
                        color: Colors.blue.shade300.withOpacity(0.7),
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CornerButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _CornerButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 60,
        height: 60,
        decoration: BoxDecoration(
          color: Colors.blue.shade700,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: Colors.blue.withOpacity(0.3),
              blurRadius: 15,
              spreadRadius: 2,
            ),
          ],
        ),
        child: Icon(icon, color: Colors.white, size: 30),
      ),
    );
  }
}

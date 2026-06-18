import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:livekit_client/livekit_client.dart';
import 'package:permission_handler/permission_handler.dart';

/// Manages a single, long-lived LiveKit room connection to the NavVision
/// voice agent.
///
/// IMPORTANT: the room connection is meant to persist for the whole app
/// session (the Python agent keeps internal state — current module,
/// nav-loop task, exit-confirmation flow, etc. — across many turns, and
/// expects the data channel to stay open the entire time). Tapping the mic
/// button does NOT connect/disconnect the room; it only enables/disables
/// the local microphone audio track. Use [connectSession] once (e.g. in
/// initState of your root widget) and [setMicEnabled] per tap.
class VoiceAgentService {
  Room _room = Room();
  final String _backendUrl; // e.g., 'http://192.168.1.100:8000'
  final String _livekitUrl; // e.g., 'wss://navvision-7cc6ji3o.livekit.cloud'

  bool _isConnected = false;
  bool _micEnabled = false;

  bool get isConnected => _isConnected;
  bool get isMicEnabled => _micEnabled;

  // Callbacks for agent commands (agent_command events)
  final Function() onGoHome;
  final Function(String) onLaunchModule;
  final Function() onCaptureScene;
  final Function() onCaptureOcr;
  final Function() onRequestGps;
  final Function(String, List<dynamic>) onMapsRoute;
  final Function(String) onStartMapsNavigation;

  // Optional: surface connection-state changes to the UI (e.g. to show
  // "reconnecting..." or disable the mic button while not connected).
  final void Function(bool connected)? onConnectionChanged;

  // Optional: surface mic-enabled changes to the UI.
  final void Function(bool enabled)? onMicChanged;

  StreamSubscription? _roomEventsSub;

  VoiceAgentService({
    required String backendUrl,
    required String livekitUrl,
    required this.onGoHome,
    required this.onLaunchModule,
    required this.onCaptureScene,
    required this.onCaptureOcr,
    required this.onRequestGps,
    required this.onMapsRoute,
    required this.onStartMapsNavigation,
    this.onConnectionChanged,
    this.onMicChanged,
  }) : _backendUrl = backendUrl,
       _livekitUrl = livekitUrl;

  Future<String> _fetchToken() async {
    final response = await http.get(
      Uri.parse('$_backendUrl/token?user_id=flutter_user'),
    );
    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      return data['token'];
    } else {
      throw Exception(
        'Failed to load LiveKit token from backend (${response.statusCode})',
      );
    }
  }

  /// Connect to the room ONCE for the whole session. The agent greets the
  /// user as soon as it joins, and the room then stays open across every
  /// module switch (navigation, scene, ocr, voice command, go-home, etc.)
  /// until the app itself disposes this service.
  ///
  /// The microphone starts ENABLED — this is an always-listening agent, not
  /// push-to-talk. [setMicEnabled] is only there for a manual mute toggle.
  Future<bool> connectSession() async {
    if (_isConnected && _room.connectionState == ConnectionState.connected) {
      print("Voice agent session already connected");
      return true;
    }

    try {
      final micPermission = await Permission.microphone.request();
      if (!micPermission.isGranted) {
        print("Microphone permission denied");
        return false;
      }

      final token = await _fetchToken();

      _room = Room();

      _room.createListener()
        ..on<RoomConnectedEvent>((event) {
          print("ROOM CONNECTED");
          _isConnected = true;
          onConnectionChanged?.call(true);
        })
        ..on<RoomDisconnectedEvent>((event) {
          print("ROOM DISCONNECTED: ${event.reason}");
          _isConnected = false;
          _micEnabled = false;
          onConnectionChanged?.call(false);
          onMicChanged?.call(false);
        })
        ..on<ParticipantConnectedEvent>((event) {
          print("PARTICIPANT JOINED: ${event.participant.identity}");
        })
        ..on<ParticipantDisconnectedEvent>((event) {
          print("PARTICIPANT LEFT: ${event.participant.identity}");
        })
        ..on<DataReceivedEvent>((event) {
          try {
            final msgData = utf8.decode(event.data);
            print("DATA RECEIVED FROM AGENT: $msgData");

            final msg = jsonDecode(msgData) as Map;
            _handleAgentCommand(msg);
          } catch (e) {
            print("DATA PARSE ERROR: $e");
          }
        });

      await _room.connect(_livekitUrl, token);
      _isConnected = true;
      onConnectionChanged?.call(true);

      // Mic defaults to ON. A failure here shouldn't fail the whole
      // connection — the room is already up and the agent can still speak
      // and receive data messages either way — so this is isolated from the
      // outer try/catch instead of letting a transient mic-track error mark
      // the entire session as disconnected.
      try {
        await _room.localParticipant?.setMicrophoneEnabled(true);
        _micEnabled = true;
        onMicChanged?.call(true);
      } catch (e) {
        print("MIC ENABLE ERROR (connection still OK): $e");
        _micEnabled = false;
        onMicChanged?.call(false);
      }

      print("Voice agent session established");
      return true;
    } catch (e, stack) {
      print("VOICE AGENT CONNECT ERROR: $e");
      print(stack);
      _isConnected = false;
      onConnectionChanged?.call(false);
      return false;
    }
  }

  /// Push-to-talk toggle. This is what the mic button on Home should call —
  /// it does NOT touch the room connection, only the local audio track.
  Future<void> setMicEnabled(bool enabled) async {
    if (!_isConnected) {
      print("Cannot toggle mic — session not connected");
      return;
    }
    await _room.localParticipant?.setMicrophoneEnabled(enabled);
    _micEnabled = enabled;
    onMicChanged?.call(enabled);
    print(enabled ? "MIC ENABLED" : "MIC DISABLED");
  }

  void _handleAgentCommand(Map msg) {
    if (msg['event'] != 'agent_command') return;

    final command = msg['command'];
    print("COMMAND TYPE: $command");

    switch (command) {
      case 'go_home':
        onGoHome();
        break;
      case 'launch_module':
        onLaunchModule(msg['module']);
        break;
      case 'capture_scene':
        onCaptureScene();
        break;
      case 'capture_ocr':
        onCaptureOcr();
        break;
      case 'request_gps':
        onRequestGps();
        break;
      case 'maps_route':
        onMapsRoute(msg['destination'], msg['steps'] ?? const []);
        break;
      case 'start_maps_navigation':
        onStartMapsNavigation(msg['query']);
        break;
      default:
        print('Unknown agent command: $command');
    }
  }

  Future<void> _publish(
    Map<String, dynamic> payload, {
    bool reliable = true,
  }) async {
    if (!_isConnected) {
      print("Skipped publish (not connected): $payload");
      return;
    }
    final bytes = utf8.encode(jsonEncode(payload));
    await _room.localParticipant?.publishData(bytes, reliable: reliable);
  }

  /// Tell the agent a module's screen has been opened (useful so the agent
  /// can confirm state if it ever needs to, though it already knows from
  /// having sent launch_module itself).
  Future<void> sendModuleStart(String module) =>
      _publish({'event': 'module_start', 'module': module});

  /// Tell the agent a module's screen was closed (back button, system back,
  /// or any other path) so its state machine resyncs to HOME even if the
  /// agent itself didn't initiate the exit.
  Future<void> sendModuleClosed() => _publish({'event': 'module_closed'});

  /// Rapid-fire pipeline narration text while navigation is active.
  Future<void> sendNavigationText(String text) =>
      _publish({'event': 'navigation_text', 'text': text}, reliable: false);

  /// Result of a scene-description capture.
  Future<void> sendSceneDescription(String description) =>
      _publish({'event': 'scene_description', 'text': description});

  /// Result of an OCR capture.
  Future<void> sendOcrText(String text) =>
      _publish({'event': 'ocr_text', 'text': text});

  /// GPS reply when the agent asks for current location.
  Future<void> sendGpsLocation(double lat, double lng) =>
      _publish({'event': 'gps_location', 'lat': lat, 'lng': lng});

  /// Tell the agent a module screen hit an unrecoverable error so it can
  /// narrate a fallback and return the user home.
  Future<void> sendModuleError(String reason) =>
      _publish({'event': 'module_error', 'reason': reason});

  /// Full teardown — only call this when the app itself is closing, not
  /// when switching between modules/screens.
  Future<void> endSession() async {
    if (!_isConnected) return;
    await _room.disconnect();
    _isConnected = false;
    _micEnabled = false;
  }
}

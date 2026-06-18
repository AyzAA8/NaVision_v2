import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class WebSocketService {
  WebSocketChannel? _channel;
  Timer? _reconnectTimer;
  bool _isConnecting = false;
  bool _shouldReconnect = true;

  bool isConnected = false;

  // Prevents sending new frame before server finishes the last one
  bool waitingForResponse = false;

  // Change this to your laptop's local IP address
  // Find it with: ipconfig (Windows) or ifconfig (Mac/Linux)
  static const String serverUrl = 'ws://192.168.18.209:8000/ws';

  // Called when server sends back an alert
  Function(Map<String, dynamic>)? onAlert;

  // Called when connection status changes (for UI update)
  Function(bool)? onConnectionChange;

  void connect() {
    if (isConnected || _isConnecting) return;
    _reconnectTimer?.cancel();
    _shouldReconnect = true;
    _isConnecting = true;
    try {
      _channel = IOWebSocketChannel.connect(
        Uri.parse(serverUrl),
        pingInterval: const Duration(seconds: 10),
      );
      isConnected = true;
      _isConnecting = false;
      onConnectionChange?.call(true);
      debugPrint('WebSocket connecting to $serverUrl');

      _channel!.stream.listen(
        (message) {
          waitingForResponse = false;

          // Parse alert JSON from backend
          try {
            final data = jsonDecode(message) as Map<String, dynamic>;
            if (data.containsKey('label')) {
              onAlert?.call(data);
            }
          } catch (e) {
            // ignore malformed messages
          }
        },
        onError: (error) {
          isConnected = false;
          waitingForResponse = false;
          _isConnecting = false;
          onConnectionChange?.call(false);
          debugPrint('WebSocket error: $error');

          // Auto-retry after 3 seconds
          if (_shouldReconnect) {
            _reconnectTimer = Timer(const Duration(seconds: 3), connect);
          }
        },
        onDone: () {
          isConnected = false;
          waitingForResponse = false;
          _isConnecting = false;
          onConnectionChange?.call(false);
          debugPrint('WebSocket closed');

          // Auto-retry after 3 seconds
          if (_shouldReconnect) {
            _reconnectTimer = Timer(const Duration(seconds: 3), connect);
          }
        },
      );
    } catch (e) {
      isConnected = false;
      _isConnecting = false;
      onConnectionChange?.call(false);
      debugPrint('WebSocket connect failed: $e');
      if (_shouldReconnect) {
        _reconnectTimer = Timer(const Duration(seconds: 3), connect);
      }
    }
  }

  // Send a JPEG frame to the backend
  void sendFrame(Uint8List nv21Bytes, int width, int height) {
    if (!isConnected || waitingForResponse || _channel == null) return;
    waitingForResponse = true;
    _channel!.sink.add(
      jsonEncode({
        'frame': base64Encode(nv21Bytes),
        'width': width,
        'height': height,
      }),
    );
    debugPrint('Frame sent: ${nv21Bytes.lengthInBytes} bytes');
    Timer(const Duration(seconds: 2), () {
      if (waitingForResponse) waitingForResponse = false;
    });
  }

  void disconnect() {
    _shouldReconnect = false;
    _reconnectTimer?.cancel();
    _channel?.sink.close();
    isConnected = false;
  }
}

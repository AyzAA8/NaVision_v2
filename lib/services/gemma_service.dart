import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;

/// Image captioning client. Calls the NavVision backend's /caption proxy
/// instead of Groq directly — the Groq API key lives only on the server,
/// never inside the shipped app.
class GemmaService {
  final String baseUrl;

  GemmaService({this.baseUrl = 'http://192.168.18.59:8000'});

  bool _isInitialized = false;
  bool get isInitialized => _isInitialized;

  Future<void> init() async {
    _isInitialized = true;
  }

  Future<String> generateCaption(
    Uint8List imageBytes, {
    String prompt =
        'Describe this image in one or two short sentences only. Be direct and concise.',
    int maxTokens = 200,
  }) async {
    _ensureReady();

    final response = await http
        .post(
          Uri.parse('$baseUrl/caption'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'image_base64': base64Encode(imageBytes),
            'prompt': prompt,
            'max_tokens': maxTokens,
          }),
        )
        .timeout(const Duration(seconds: 20));

    if (response.statusCode != 200) {
      throw Exception('Caption error [${response.statusCode}]: ${response.body}');
    }

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return (decoded['caption'] as String).trim();
  }

  void _ensureReady() {
    if (!_isInitialized) {
      throw Exception('GemmaService not initialized. Call init() first.');
    }
  }

  Future<void> dispose() async {
    _isInitialized = false;
  }
}

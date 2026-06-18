import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;

class GemmaService {
  // TODO: Load from secure storage or environment, NOT hardcoded
  static const _groqApiKey = '';
  static const _groqUrl = 'https://api.groq.com/openai/v1/chat/completions';
  static const _model = 'meta-llama/llama-4-scout-17b-16e-instruct';

  bool _isInitialized = false;
  bool get isInitialized => _isInitialized;

  Future<void> init() async {
    try {
      // Quick ping to verify API key works
      final response = await http
          .get(
            Uri.parse('https://api.groq.com/openai/v1/models'),
            headers: {'Authorization': 'Bearer $_groqApiKey'},
          )
          .timeout(const Duration(seconds: 5));

      if (response.statusCode != 200) {
        throw Exception('Invalid Groq API key or unreachable');
      }

      _isInitialized = true;
      print('✅ Groq connected.');
    } catch (e) {
      throw Exception('Groq init failed: $e');
    }
  }

  Future<String> generateText(String prompt) async {
    _ensureReady();
    return _generate(prompt: prompt);
  }

  Future<String> generateCaption(
    Uint8List imageBytes, {
    String prompt =
        'Describe this image in one or two short sentences only. Be direct and concise.',
  }) async {
    _ensureReady();
    return _generate(prompt: prompt, imageBytes: imageBytes);
  }

  Future<String> _generate({
    required String prompt,
    Uint8List? imageBytes,
  }) async {
    final messages = <Map<String, dynamic>>[];

    if (imageBytes != null) {
      final base64Image = base64Encode(imageBytes);
      messages.add({
        'role': 'user',
        'content': [
          {
            'type': 'image_url',
            'image_url': {'url': 'data:image/jpeg;base64,$base64Image'},
          },
          {'type': 'text', 'text': prompt},
        ],
      });
    } else {
      messages.add({'role': 'user', 'content': prompt});
    }

    print('📤 Sending to Groq...');

    final response = await http
        .post(
          Uri.parse(_groqUrl),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $_groqApiKey',
          },
          body: jsonEncode({
            'model': _model,
            'messages': messages,
            'max_tokens': 60,
            'temperature': 0.3,
          }),
        )
        .timeout(const Duration(seconds: 10));

    print('📥 Groq status: ${response.statusCode}');

    if (response.statusCode != 200) {
      throw Exception('Groq error [${response.statusCode}]: ${response.body}');
    }

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    return (decoded['choices'][0]['message']['content'] as String).trim();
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

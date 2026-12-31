// Scene images through the Venice API.
//
// The chat model writes an English prompt from the recent messages, Venice
// draws it. Send safe_mode explicitly to override the API key default.

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/models.dart';

const veniceBaseUrl = 'https://api.venice.ai/api/v1';

/// SecureKeys slot for the Venice key; the key never enters the JSON blob.
const imageGenKeySlot = 'image-gen';

const _maxSide = 1280;

class VeniceImageModel {
  final String id;

  /// Empty for pixel-sized models, which take width/height instead.
  final List<String> aspectRatios;
  final int promptLimit;
  final bool styleReferences;

  const VeniceImageModel(this.id,
      {this.aspectRatios = const [],
      this.promptLimit = 1500,
      this.styleReferences = false});
}

class GeneratedImage {
  final Uint8List bytes;

  /// Non-null when Venice blurred or blocked the picture.
  final String? notice;

  const GeneratedImage(this.bytes, {this.notice});
}

Map<String, String> _headers(String key) => {
      'Authorization': 'Bearer $key',
      'Content-Type': 'application/json',
    };

Exception _failure(http.Response r) {
  final hint = switch (r.statusCode) {
    401 => 'check the Venice API key',
    402 => 'not enough Venice balance',
    429 => 'rate limit, try again later',
    _ => null,
  };
  var detail = utf8.decode(r.bodyBytes, allowMalformed: true);
  if (detail.length > 200) detail = detail.substring(0, 200);
  return Exception('Venice ${r.statusCode}: ${hint ?? detail}');
}

Future<List<VeniceImageModel>> listImageModels(String key,
    {http.Client? client}) async {
  final c = client ?? http.Client();
  try {
    final r = await c
        .get(Uri.parse('$veniceBaseUrl/models?type=image'),
            headers: _headers(key))
        .timeout(const Duration(seconds: 30));
    if (r.statusCode != 200) throw _failure(r);
    final data = jsonDecode(utf8.decode(r.bodyBytes))['data'] as List;
    return [
      for (final m in data)
        VeniceImageModel(
          m['id'] as String,
          aspectRatios: [
            for (final a
                in (m['model_spec']?['constraints']?['aspectRatios'] as List?) ??
                    const [])
              '$a',
          ],
          promptLimit: (m['model_spec']?['constraints']?['promptCharacterLimit']
                      as num?)
                  ?.toInt() ??
              1500,
          styleReferences: m['model_spec']?['supportsStyleReferences'] == true ||
              m['model_spec']?['constraints']?['supportsStyleReferences'] ==
                  true,
        ),
    ];
  } finally {
    if (client == null) c.close();
  }
}

/// Pixel size for "w:h" with the long side at the API maximum, in steps of 16.
(int, int) pixelSize(String ratio) {
  final parts = ratio.split(':').map(int.tryParse).toList();
  final w = parts.first ?? 1;
  final h = parts.last ?? 1;
  int snap(double v) => (v / 16).floor() * 16;
  return w >= h
      ? (_maxSide, snap(_maxSide * h / w))
      : (snap(_maxSide * w / h), _maxSide);
}

Future<GeneratedImage> generateImage({
  required String key,
  required ImageGenSettings settings,
  required String prompt,
  int? seed,
  String? styleImage,
  http.Client? client,
}) async {
  final (width, height) = pixelSize(settings.aspectRatio);
  // The request schema is strict: send one sizing style, never both.
  final body = <String, Object>{
    'model': settings.model,
    'prompt': prompt.length > settings.promptLimit
        ? prompt.substring(0, settings.promptLimit)
        : prompt,
    'safe_mode': settings.safeMode,
    'format': 'webp',
    'return_binary': false,
    'seed': ?seed,
    if (settings.styleReferences && styleImage != null)
      'style_references': [
        {'image': styleImage, 'strength': 0.5},
      ],
    if (settings.usesAspectRatio)
      'aspect_ratio': settings.aspectRatio
    else ...{'width': width, 'height': height},
  };
  final c = client ?? http.Client();
  try {
    final r = await c
        .post(Uri.parse('$veniceBaseUrl/image/generate'),
            headers: _headers(key), body: jsonEncode(body))
        .timeout(const Duration(minutes: 3));
    if (r.statusCode != 200) throw _failure(r);
    final images = jsonDecode(utf8.decode(r.bodyBytes))['images'] as List?;
    if (images == null || images.isEmpty) {
      throw Exception('Venice returned no image.');
    }
    return GeneratedImage(
      base64Decode(images.first as String),
      notice: r.headers['x-venice-is-content-violation'] == 'true'
          ? 'Venice blocked this picture.'
          : r.headers['x-venice-is-blurred'] == 'true'
              ? 'Venice blurred this picture.'
              : null,
    );
  } finally {
    if (client == null) c.close();
  }
}

/// The same number for a character on every run (FNV-1a), so pictures of one
/// character start from the same noise.
int characterSeed(String id) {
  var h = 0x811c9dc5;
  for (final unit in id.codeUnits) {
    h = ((h ^ unit) * 0x01000193) & 0xffffffff;
  }
  return h % 999999999;
}

/// Instruction for writing a character's fixed look from the card (and the
/// avatar, when attached).
const lookSystem =
    'You write a reusable character sheet for an image generator, in English, '
    'as comma-separated tags under 400 characters. First the art style (copy '
    'the attached picture\'s style if there is one), then apparent age, body '
    'type, face, hair colour and cut, eye colour, distinctive features, usual '
    'clothes. No names, no background, no pose, nothing sexual. Reply with '
    'the tags only.';

const _promptSystem =
    'You write prompts for an image generator. From the roleplay excerpt, '
    'describe the single current moment in English as one comma-separated '
    'prompt under 700 characters: action, pose and expression, clothes only '
    'if they changed, place, lighting, mood. The character\'s looks and the '
    'art style are added separately, do not repeat them. No names, no '
    'dialogue, no real people. Reply with the prompt only.';

const _safeScene = 'Keep it safe for work: no nudity or sexual content.';
const _adultScene =
    'Preserve intimate details present in the excerpt only for clearly adult '
    'fictional characters. Use a non-photorealistic illustration for adult '
    'scenes. If any participant is underage or age is unclear, keep the scene '
    'nonsexual and fully clothed. Do not add intimacy to ordinary scenes.';

/// Turns for the chat model: who [character] is and the last few
/// messages up to and including [upTo].
List<(String, String)> scenePromptTurns({
  required List<Message> messages,
  required Message upTo,
  required String character,
  required bool safeMode,
}) {
  final end = messages.indexWhere((m) => m.id == upTo.id);
  final shown = [
    for (final m in messages.take(end < 0 ? messages.length : end + 1))
      if (!m.deleted && m.text.trim().isNotEmpty) m,
  ];
  final recent = shown.skip(shown.length > 6 ? shown.length - 6 : 0);
  return [
    ('system', '$_promptSystem ${safeMode ? _safeScene : _adultScene}'),
    (
      'user',
      'Character:\n$character\n\nExcerpt:\n'
          '${recent.map((m) => '${m.kind.name}: ${m.text}').join('\n\n')}',
    ),
  ];
}

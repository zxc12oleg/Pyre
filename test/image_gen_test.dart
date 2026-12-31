import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pyre/models/models.dart';
import 'package:pyre/services/attachment_refs.dart';
import 'package:pyre/services/image_gen.dart';

void main() {
  test('pixel request: safe mode off by default, size capped, notice surfaced', () async {
    late Map<String, dynamic> sent;
    final client = MockClient((r) async {
      sent = jsonDecode(r.body) as Map<String, dynamic>;
      expect(r.headers['Authorization'], 'Bearer k');
      return http.Response(jsonEncode({'images': ['aGk=']}), 200,
          headers: {'x-venice-is-blurred': 'true'});
    });
    final image = await generateImage(
      key: 'k',
      settings: ImageGenSettings(model: 'm', aspectRatio: '16:9'),
      prompt: 'p',
      client: client,
    );
    expect(sent['safe_mode'], false);
    expect([sent['width'], sent['height']], [1280, 720]);
    expect(sent.containsKey('aspect_ratio'), false);
    expect(image.bytes, utf8.encode('hi'));
    expect(image.notice, contains('blurred'));
  });

  test('old settings disable blur and explicit choices survive reload', () {
    expect(ImageGenSettings.fromJson({'model': 'm'}).safeMode, isFalse);
    for (final enabled in [true, false]) {
      final saved = ImageGenSettings(safeMode: enabled).toJson();
      expect(ImageGenSettings.fromJson(saved).safeMode, enabled);
    }
  });

  test('scene instructions follow the Venice safe mode switch', () {
    final message = Message(id: 'a', kind: MessageKind.char);
    String instruction(bool enabled) => scenePromptTurns(
          messages: [message],
          upTo: message,
          character: 'A fictional adult',
          safeMode: enabled,
        ).first.$2;
    expect(instruction(true), contains('Keep it safe for work'));
    expect(instruction(false), isNot(contains('Keep it safe for work')));
    expect(instruction(false), contains('Preserve intimate details'));
  });

  test('aspect-ratio model sends no width/height', () async {
    late Map<String, dynamic> sent;
    final client = MockClient((r) async {
      sent = jsonDecode(r.body) as Map<String, dynamic>;
      return http.Response('nope', 401);
    });
    await expectLater(
      generateImage(
        key: 'k',
        settings: ImageGenSettings(
            model: 'm', aspectRatio: '3:4', usesAspectRatio: true, safeMode: true),
        prompt: 'p',
        client: client,
      ),
      throwsA(predicate((e) => '$e'.contains('API key'))),
    );
    expect(sent['safe_mode'], true);
    expect(sent['aspect_ratio'], '3:4');
    expect(sent.containsKey('width'), false);
  });

  test('one character keeps its seed; style reference only if supported',
      () async {
    expect(characterSeed('a'), characterSeed('a'));
    expect(characterSeed('a'), isNot(characterSeed('b')));
    final sent = <Map<String, dynamic>>[];
    final client = MockClient((r) async {
      sent.add(jsonDecode(r.body) as Map<String, dynamic>);
      return http.Response(jsonEncode({'images': ['aGk=']}), 200);
    });
    for (final supported in [false, true]) {
      await generateImage(
        key: 'k',
        settings: ImageGenSettings(model: 'm', styleReferences: supported),
        prompt: 'p',
        seed: 7,
        styleImage: 'data:image/png;base64,aGk=',
        client: client,
      );
    }
    expect(sent.first['seed'], 7);
    expect(sent.first.containsKey('style_references'), false);
    expect(sent.last['style_references'], hasLength(1));
    final s = ImageGenSettings.fromJson(
        ImageGenSettings(looks: {'c': 'red hair'}).toJson());
    expect(s.looks, {'c': 'red hair'});
  });

  test('message pictures round-trip and are kept from cleanup', () {
    final m = Message(id: 'a', kind: MessageKind.char);
    expect(m.toJson().containsKey('images'), false);
    final branch = Message(id: 'b', kind: MessageKind.user)
      ..images = ['pyre://attachment/bb'];
    m
      ..images = ['pyre://attachment/aa']
      ..downstreamByVariant[0] = [branch];
    final back = Message.fromJson(m.toJson());
    expect(messageImageRefs([back]),
        ['pyre://attachment/aa', 'pyre://attachment/bb']);
  });
}

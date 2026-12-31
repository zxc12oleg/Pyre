import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pyre/models/models.dart';
import 'package:pyre/services/store_backend.dart';
import 'package:pyre/services/world_background.dart';
import 'package:pyre/state/app_store.dart';

class _Backend implements StoreBackend {
  final writes = <Map<String, dynamic>>[];
  @override
  Future<Map<String, dynamic>?> load() async => null;
  @override
  Future<void> save(Map<String, dynamic> blob) async {
    writes.add(blob);
  }

  @override
  Future<void> clear() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Backend backend;
  late AppStore store;
  late Chat chat;
  late DateTime now;
  late Completer<String> response;
  late Completer<void> started;
  late WorldRunner runner;
  late int calls;
  setUp(() {
    now = DateTime(2026, 12, 31, 11);
    backend = _Backend();
    store = AppStore(storage: backend);
    store.characters.add(Character(id: 'c', name: 'Alex'));
    store.providers.add(
      ApiProvider(
        id: 'p',
        name: 'mock',
        baseUrl: 'https://mock.invalid',
        apiKey: 'mock',
        model: 'test',
      ),
    );
    store.activeProviderId = 'p';
    chat = Chat(
      id: 'chat',
      characterIds: ['c'],
      modes: ChatModes(livingWorld: true),
      messages: [
        for (final k in [MessageKind.user, MessageKind.char])
          Message(
            id: k.name,
            kind: k,
            variants: ['hello'],
            createdAt: now
                .subtract(const Duration(hours: 5))
                .millisecondsSinceEpoch,
          ),
      ],
    );
    store.chats.add(chat);
    calls = 0;
    started = Completer();
    response = Completer();
    runner = WorldRunner(
      store,
      clock: () => now,
      request: (turns) {
        calls++;
        if (!started.isCompleted) started.complete();
        return response.future;
      },
    );
  });
  tearDown(() => store.dispose());
  test(
    'reserves before calling, coalesces open and job, saves before notifying',
    () async {
      final pending = runner.run();
      await started.future;
      expect(backend.writes, isNotEmpty);
      expect(chat.worldEvents.single.messageId, isEmpty);
      expect(await runner.run(openedId: chat.id), isNull);
      response.complete('Hi!\nEVENT: Arrived');
      expect(await pending, {'id': 'chat', 'name': 'Alex'});
      expect(backend.writes.length, greaterThanOrEqualTo(2));
      expect(chat.messages.last.text, 'Hi!');
      expect(chat.worldEvents.single.messageId, chat.messages.last.id);
      now = now.add(const Duration(hours: 6));
      expect(await runner.run(), isNull);
      expect(calls, 1);
    },
  );
  test(
    'no request for another chat, disabled setting or quiet hours',
    () async {
      expect(await runner.run(openedId: 'elsewhere'), isNull);
      chat.modes.livingWorld = false;
      expect(await runner.run(), isNull);
      chat.modes.livingWorld = true;
      now = DateTime(2026, 12, 31, 23);
      expect(await runner.run(), isNull);
      expect(calls, 0);
    },
  );
  test('SKIP consumes quota across chats without posting', () async {
    response.complete('SKIP');
    expect(await runner.run(), isNull);
    now = now.add(const Duration(hours: 5));
    expect(await runner.run(), isNull);
    now = now.add(const Duration(hours: 5));
    store.chats.add(
      Chat.fromJson(chat.toJson())
        ..id = 'another'
        ..worldEvents = [],
    );
    expect(await runner.run(), isNull);
    expect(calls, 2);
    expect(chat.messages, hasLength(2));
  });
  for (final change in ['cancel', 'turn', 'disable', 'quiet', 'draft']) {
    test('discard late result after $change', () async {
      var draft = false;
      final pending = runner.run(allowed: () => !draft);
      await started.future;
      switch (change) {
        case 'cancel':
          runner.cancel();
        case 'turn':
          store.addMessage(chat.id, Message(id: 'new', kind: MessageKind.user));
        case 'disable':
          chat.modes.livingWorld = false;
        case 'quiet':
          now = DateTime(2026, 12, 31, 23);
        case 'draft':
          draft = true;
      }
      response.complete('Late!');
      expect(await pending, isNull);
      expect(chat.messages.last.text, isNot('Late!'));
      expect(chat.worldEvents.single.messageId, isEmpty);
    });
  }
}

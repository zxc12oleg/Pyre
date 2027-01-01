// Living world rules: when a character may act on their own, what counts
// against the daily limit, and the real-time note.

import 'package:flutter_test/flutter_test.dart';

import 'package:pyre/models/models.dart';
import 'package:pyre/services/world_tick.dart';

final _noon = DateTime(2026, 6, 10, 12);

Message _msg(String id, MessageKind kind, DateTime at) => Message(
    id: id,
    kind: kind,
    variants: ['text $id'],
    createdAt: at.millisecondsSinceEpoch);

Chat _chat({String id = 'chat', bool living = true}) => Chat(
      id: id,
      characterIds: ['c'],
      modes: ChatModes(livingWorld: living),
      messages: [
        _msg('u', MessageKind.user, _noon.subtract(const Duration(hours: 6))),
        _msg('a', MessageKind.char, _noon.subtract(const Duration(hours: 5))),
      ],
    );

void main() {
  test('only a quiet living-world chat is picked, never at night', () {
    final chat = _chat();

    expect(pickWorldTickChat([chat], _noon), same(chat));
    expect(pickWorldTickChat([_chat(living: false)], _noon), isNull);
    expect(pickWorldTickChat([chat], DateTime(2026, 6, 10, 23)), isNull);
    expect(
        pickWorldTickChat(
            [chat], _noon.subtract(const Duration(hours: 2))), // too soon
        isNull);
  });

  test('an opened chat is picked even when another one is more recent', () {
    final older = _chat(id: 'older');
    final newer = _chat(id: 'newer');
    newer.messages.last.createdAt += 1000;

    expect(pickWorldTickChat([older, newer], _noon), same(newer));
    expect(pickWorldTickChat([older, newer], _noon, onlyId: 'older'),
        same(older));

    newer.messages.last.heardBy = ['c'];
    expect(pickWorldTickChat([older, newer], _noon), same(older));
  });

  test('no second message until the user answers', () {
    final chat = _chat();
    final event = recordWorldAttempt(chat, _noon);
    applyWorldTick(chat, event, const WorldTickResult('hi', 'note'),
        now: _noon);

    final nextDay = _noon.add(const Duration(days: 2));
    expect(pickWorldTickChat([chat], nextDay), isNull);

    chat.messages.add(_msg('u2', MessageKind.user, nextDay));
    chat.messages.add(_msg('a2', MessageKind.char, nextDay));
    expect(pickWorldTickChat([chat], nextDay.add(const Duration(hours: 5))),
        isNotNull);
  });

  test('failed attempts count against the limit across chats', () {
    final a = _chat(id: 'a');
    final b = _chat(id: 'b');
    recordWorldAttempt(a, _noon);
    recordWorldAttempt(a, _noon);

    expect(pickWorldTickChat([a, b], _noon), isNull);
    // Attempts survive a save and reload, so a restart cannot reset them.
    expect(pickWorldTickChat([Chat.fromJson(a.toJson()), b], _noon), isNull);
  });

  test('the reply is split into message and note, and SKIP is silence', () {
    final result = parseWorldTickReply('Where are you?\nEVENT: It rained.')!;

    expect(result.message, 'Where are you?');
    expect(result.note, 'It rained.');
    expect(parseWorldTickReply('SKIP'), isNull);
    expect(parseWorldTickReply('  '), isNull);
  });

  test('whispers never enter a background request', () {
    final chat = _chat();
    chat.messages.insert(
        1, _msg('secret', MessageKind.user, _noon)..heardBy = ['c']);
    final turns = buildWorldTickTurns(chat,
        character: Character(
            id: 'c',
            name: 'Sera',
            description: 'x',
            createdAt: 0,
            updatedAt: 0),
        userName: 'Ann',
        now: _noon);

    expect(turns.map((t) => t.content).join(), isNot(contains('text secret')));
  });

  test('persona, lore and off-screen notes reach the request', () {
    final chat = _chat();
    final event = recordWorldAttempt(chat, _noon);
    final sent = applyWorldTick(
        chat, event, const WorldTickResult('hi', 'It rained.'),
        now: _noon);
    final turns = buildWorldTickTurns(chat,
        character: Character(id: 'c', name: 'Sera'),
        userName: 'Ann',
        persona: Persona(id: 'p', name: 'Ann', description: 'Ann is a smith.'),
        books: [
          Lorebook(id: 'b', name: 'b', entries: [
            LoreEntry(id: 'e', keys: ['text'], content: 'The city floats.'),
          ]),
        ],
        now: _noon);
    final system = turns.first.content;

    expect(system, contains('Ann is a smith.'));
    expect(system, contains('The city floats.'));
    expect(system, contains('It rained.'));
    expect(
        buildWorldEventsBlock(chat, exceptMessageId: sent.id), isEmpty);
    sent.deleted = true;
    expect(buildWorldEventsBlock(chat), isEmpty);
  });

  test('the time note appears only after a real break', () {
    final chat = _chat();
    expect(buildWorldTimeBlock(chat), isEmpty);

    chat.messages.add(
        _msg('u2', MessageKind.user, _noon.add(const Duration(days: 3))));
    expect(buildWorldTimeBlock(chat), contains('3 days'));
  });
}

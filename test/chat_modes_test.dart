// Scene options: the d20 roll is tied to the last user message, and a chat
// with nothing switched on adds nothing to the prompt.

import 'package:flutter_test/flutter_test.dart';

import 'package:pyre/models/models.dart';
import 'package:pyre/services/chat_prompt_builder.dart';

Message _msg(String id, MessageKind kind, [String text = 'x']) =>
    Message(id: id, kind: kind, variants: [text]);

Chat _chat(List<Message> messages, {ChatModes? modes}) => Chat(
    id: 'chat', characterIds: ['c'], messages: messages, modes: modes);

int _roll(Chat chat) => int.parse(RegExp(r'is (\d+)\.')
    .firstMatch(buildChatModesBlock(chat))!
    .group(1)!);

ChatModes _dice() => ChatModes(rpg: true, dice: true);

void main() {
  test('the same user message always gives the same roll', () {
    final first = _chat([_msg('u1', MessageKind.user)], modes: _dice());
    // A regenerated reply and an edited message keep the message id.
    final again = _chat([
      _msg('u1', MessageKind.user, 'edited'),
      _msg('a1', MessageKind.char),
    ], modes: _dice());

    expect(_roll(again), _roll(first));
  });

  test('the roll follows the newest user message and stays within d20', () {
    final rolls = <int>{};
    for (var i = 0; i < 200; i++) {
      final roll = _roll(_chat([
        _msg('old', MessageKind.user),
        _msg('u$i', MessageKind.user),
      ], modes: _dice()));
      expect(roll, inInclusiveRange(1, 20));
      rolls.add(roll);
    }
    expect(rolls.length, greaterThan(1));
  });

  test('dice need RPG mode, and default options add nothing', () {
    final messages = [_msg('u1', MessageKind.user)];

    expect(buildChatModesBlock(_chat(messages)), isEmpty);
    expect(
        buildChatModesBlock(_chat(messages, modes: ChatModes(dice: true))),
        isEmpty);
  });

  test('options survive a JSON round trip and are omitted when default', () {
    expect(_chat([]).toJson().containsKey('modes'), isFalse);

    final restored = Chat.fromJson(
        _chat([], modes: ChatModes(rpg: true, dice: true, no: 'spiders'))
            .toJson());

    expect(restored.modes.dice, isTrue);
    expect(restored.modes.no, 'spiders');
  });
}

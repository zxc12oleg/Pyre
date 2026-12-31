import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyre/models/models.dart';
import 'package:pyre/services/rp_dynamics.dart';
import 'package:pyre/widgets/rp_controls.dart';

void main() {
  late Chat chat;
  setUp(() {
    chat = Chat.fromJson({
      'id': 'old',
      'characterIds': ['a'],
    });
  });
  String? direction() =>
      rpDirection(chat, responderId: 'a', inFlightId: 'stream');
  test('legacy defaults preserve guide and JSON', () {
    expect(direction(), isNull);
    expect(chat.toJson().containsKey('modes'), isFalse);
    expect(rpDirection(chat, responderId: 'a', guide: ' go '), ' go ');
  });
  test('only selected, completed replies by this speaker count', () {
    chat.characterIds.add('b');
    chat.modes.antiRepeat = true;
    const phrase = 'Она чуть улыбнулась';
    Message msg(String id) => Message(
      id: id,
      kind: MessageKind.char,
      characterId: 'a',
      variants: [phrase],
    );
    chat.messages.addAll([
      msg('1')..variants = ['$phrase, $phrase'],
      msg('2')..characterId = 'b',
      msg('3')..kind = MessageKind.user,
      msg('4')..deleted = true,
      msg('stream'),
      msg('5')
        ..variants = [phrase, 'other']
        ..selectedVariant = 1,
    ]);
    expect(direction(), isNull);
    chat.messages.add(msg('6')..variants = ['*ОНА чуть улыбнулась!*']);
    expect(direction(), contains('она чуть улыбнулась'));
    chat.modes.antiRepeat = false;
    expect(direction(), isNull);
  });
  test('world and initiative survive reload independently of RPG', () {
    chat.modes = ChatModes(livingWorld: true, initiative: 'leading');
    chat = Chat.fromJson(chat.toJson());
    expect(direction(), contains('offscreen'));
    expect(direction(), contains('Take initiative'));
    chat.modes.initiative = 'reserved';
    expect(
      rpDirection(chat, responderId: 'a', guide: 'custom'),
      endsWith('custom'),
    );
    expect(direction(), contains('React'));
  });
  testWidgets('all three pacing options emit a distinct direction', (
    tester,
  ) async {
    final picks = <String>{};
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PaceChoices(onPick: picks.add)),
      ),
    );
    for (final label in ['Помедленнее', 'Смелее', 'Смени обстановку']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(picks.length, 3);
  });
  testWidgets('controls save per chat', (tester) async {
    var saves = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showRpControls(context, chat.modes, () => saves++),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    for (final label in [
      'open',
      'Меньше повторов',
      'Живой мир',
      'Берёт инициативу',
    ]) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(saves, 3);
    expect(chat.modes.antiRepeat, isTrue);
    expect(chat.modes.livingWorld, isTrue);
    expect(chat.modes.initiative, 'leading');
  });
}

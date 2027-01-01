import 'package:flutter_test/flutter_test.dart';
import 'package:pyre/models/models.dart';
import 'package:pyre/services/lorebook_inject.dart';
import 'package:pyre/services/lorebook_ru_keys.dart';

bool fires(String key, String text) => evaluateLoreEntryTrigger(
      text,
      LoreEntry(id: 'e', keys: [key]),
    ).triggered;

void main() {
  test('declined forms fire', () {
    const cases = {
      'эльф': 'Я говорю с эльфами',
      'замок': 'мы подошли к замку',
      'отец': 'письмо отца',
      'королева': 'у королевы',
      'Чёрный лес': 'вышли из черного леса',
      'конь': 'верхом на коне',
      'ад': 'врата ада',
      'Лена': 'письмо от Лены',
      'Катя': 'пошли с Катей',
      'книга': 'полка книг',
      'море': 'у самого моря',
      'Юрий': 'позвони Юрию',
      'герой': 'подвиг героя',
    };
    cases.forEach((k, t) => expect(fires(k, t), isTrue, reason: '$k / $t'));
  });

  test('stem changes fire', () {
    const cases = {
      'день': 'с того дня',
      'пёс': 'погладил пса',
      'сон': 'не было сна',
      'лев': 'рык льва',
      'огонь': 'у огня',
      'палец': 'кольцо с пальца',
      'Павел': 'дом Павла',
      'кошка': 'приют для кошек',
      'девушка': 'пять девушек',
      'белка': 'стая белок',
      'копейка': 'ни копеек',
      'окно': 'нет окон',
      'сестра': 'у трёх сестёр',
      'мать': 'письмо матери',
      'друг': 'мои друзья',
      'человек': 'толпа людей',
      'ребёнок': 'смех детей',
      'имя': 'нет имени',
      'Чёрный пёс': 'след чёрного пса',
    };
    cases.forEach((k, t) => expect(fires(k, t), isTrue, reason: '$k / $t'));
  });

  test('case-sensitive keys keep their stem changes', () {
    final entry = LoreEntry(id: 'e', keys: ['Павел'], caseSensitive: true);
    expect(evaluateLoreEntryTrigger('дом Павла', entry).triggered, isTrue);
  });

  test('look-alike words stay quiet', () {
    const cases = {
      'ад': 'мне надо идти',
      'кот': 'тот, который пришёл',
      'лес': 'по лестнице',
      'Лена': 'какая лень',
      'Катя': 'морской кат',
      'стол': 'столь долго',
      'мир': 'мирный договор',
    };
    cases.forEach((k, t) => expect(fires(k, t), isFalse, reason: '$k / $t'));
  });

  test('latin keys behave as before', () {
    expect(fires('elf', 'an Elf!'), isTrue);
    expect(fires('elf', 'myself'), isFalse);
  });

  test('russian keys are appended, originals kept', () async {
    final book = Lorebook(id: 'b', name: 'b', entries: [
      LoreEntry(id: 'e', keys: ['elf'], content: 'Elves.'),
    ]);
    final n = await addRussianKeys(
        book, (_) async => '```json\n{"0":["эльф","elf"]}\n```');
    expect(n, 1);
    expect(book.entries.single.keys, ['elf', 'эльф']);
  });

  test('bad reply leaves the book untouched', () async {
    final book = Lorebook(id: 'b', name: 'b', entries: [
      LoreEntry(id: 'e', keys: ['elf']),
    ]);
    await expectLater(
        addRussianKeys(book, (_) async => 'sorry'), throwsFormatException);
    expect(book.entries.single.keys, ['elf']);
  });
}

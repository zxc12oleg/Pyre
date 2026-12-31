import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:pyre/models/models.dart';
import 'package:pyre/screens/chat_screen.dart';
import 'package:pyre/services/chat_api.dart' show debugHttpClientFactory;
import 'package:pyre/services/chat_prompt_builder.dart';
import 'package:pyre/services/live_sheet.dart';
import 'package:pyre/services/memory.dart';
import 'package:pyre/services/rp_dynamics.dart';
import 'package:pyre/services/store_backend.dart';
import 'package:pyre/state/app_store.dart';

class _Backend implements StoreBackend {
  @override
  Future<Map<String, dynamic>?> load() async => null;
  @override
  Future<void> save(Map<String, dynamic> blob) async {}
  @override
  Future<void> clear() async {}
}

void main() {
  final a = Character(id: 'a', name: 'Alya', description: 'authorA_marker');
  final b = Character(id: 'b', name: 'Bora', description: 'authorB_marker');
  final book = Lorebook(
    id: 'book',
    name: 'Test',
    entries: [
      LoreEntry(id: 'entry', keys: ['bluekey'], content: 'treasuremarker'),
    ],
  );
  late Chat chat;
  setUp(() {
    chat = Chat(
      id: 'group',
      characterIds: ['a', 'b'],
      characterSnapshots: {'a': a, 'b': b},
      attachedLorebookIds: ['book'],
      memoryEnabled: false,
      liveSheetEnabled: false,
      messages: [
        Message(
          id: 'public',
          kind: MessageKind.user,
          variants: ['marketplace'],
        ),
        Message(id: 'question', kind: MessageKind.user, variants: ['bluekey'])
          ..heardBy = ['b'],
        for (final id in ['reply', 'reply2'])
          Message(
            id: id,
            kind: MessageKind.char,
            characterId: 'b',
            variants: ['sapphire secret hiding place'],
          )..heardBy = ['b'],
      ],
    );
  });
  String prompt(Character c, {bool party = false}) => buildChatPrompt(
    ChatPromptInputs(
      chat: chat,
      character: c,
      persona: null,
      preset: null,
      responderId: c.id,
      beatsCap: 0,
      lookupCharacter: (id) => chat.characterSnapshots[id],
      lookupBook: (_) => book,
      partyMode: party,
    ),
  ).turns.map((t) => t.content).join(' ');
  void publicOnly(String text) {
    expect(text, contains('marketplace'));
    for (final key in ['bluekey', 'sapphire', 'treasuremarker']) {
      expect(text, isNot(contains(key)));
    }
  }

  test(
    'after reload only listener gets question, reply and triggered lore',
    () {
      chat = Chat.fromJson(chat.toJson());
      publicOnly(prompt(a));
      publicOnly(prompt(b, party: true));
      for (final key in ['bluekey', 'sapphire', 'treasuremarker']) {
        expect(prompt(b), contains(key));
      }
    },
  );
  test('no secret in recap, live sheet or repetition hints', () {
    publicOnly(
      buildSummariserBodyForTest(
        chat: chat,
        startExclusive: -1,
        endInclusive: 3,
        priorContext: [],
      ),
    );
    publicOnly(
      buildUpdateBody(
        chat: chat,
        active: LiveSheetSnapshot(id: 's', anchorMessageId: '', pathHash: ''),
      ),
    );
    chat.modes.antiRepeat = true;
    expect(rpDirection(chat, responderId: 'b'), isNull);
  });
  Future<List<String>> pumpChat(
    WidgetTester tester, {
    bool fallback = false,
  }) async {
    final store = AppStore(storage: _Backend());
    store.characters.addAll([a, b]);
    store.chats.add(chat);
    store.providers.add(
      ApiProvider(
        id: 'p',
        name: 'Fake',
        baseUrl: 'https://mock.invalid/v1',
        apiKey: 'mock',
        model: 'mock',
      ),
    );
    if (fallback) {
      store.providers.add(
        ApiProvider(
          id: 'p2',
          name: 'Backup',
          baseUrl: 'https://mock.invalid/v1',
          apiKey: 'mock',
          model: 'backup',
        ),
      );
    }
    store.activeProviderId = 'p';
    final requests = <String>[];
    debugHttpClientFactory = () => MockClient((request) async {
      requests.add(request.body);
      if (fallback && requests.length == 1) {
        return http.Response(
          '{"choices":[{"message":{"content":""}}]}',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        '{"choices":[{"message":{"content":"understood"}}]}',
        200,
        headers: {'content-type': 'application/json'},
      );
    });
    addTearDown(() => debugHttpClientFactory = null);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppStore>.value(
        value: store,
        child: MaterialApp(home: ChatScreen(chatId: chat.id)),
      ),
    );
    await tester.pumpAndSettle();
    return requests;
  }

  for (final action in [
    'Regenerate (new variant)',
    'Continue (extend this message)',
  ]) {
    testWidgets('public author A keeps B’s whispers out of $action', (
      tester,
    ) async {
      final original = Message(
        id: 'publicA',
        kind: MessageKind.char,
        characterId: 'a',
        variants: ['public answer'],
      );
      chat.messages.add(original);
      final requests = await pumpChat(tester);
      await tester.tap(find.text('Bora').last);
      await tester.pumpAndSettle();
      await tester.longPress(
        find.textContaining('public answer', findRichText: true).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, action));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      publicOnly(requests.single);
      expect(requests.single, contains('authorA_marker'));
      expect(chat.messages.last.id, original.id);
      expect(chat.messages.last.characterId, 'a');
      expect(chat.messages.last.heardBy, isEmpty);
      expect(chat.messages.last.text, contains('understood'));
    });
  }
  testWidgets('switching providers keeps public author A after selecting B', (
    tester,
  ) async {
    final requests = await pumpChat(tester, fallback: true);
    await tester.enterText(find.byType(TextField).first, 'public action');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_upward));
    await tester.pumpAndSettle();
    expect(chat.messages.last.characterId, 'a');
    await tester.tap(find.text('Bora').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Try Backup'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Try Backup'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(requests, hasLength(2));
    expect(requests.last, contains('backup'));
    publicOnly(requests.last);
    expect(requests.last, contains('authorA_marker'));
    expect(chat.messages.last.characterId, 'a');
    expect(chat.messages.last.heardBy, isEmpty);
    expect(chat.messages.last.text, 'understood');
  });
  for (final party in [false, true]) {
    testWidgets('whisper exchange, party=$party', (tester) async {
      chat.messages = [];
      chat.partyMode = party;
      final requests = await pumpChat(tester);
      await tester.tap(find.byTooltip('Guide / Impersonate / OOC / System'));
      await tester.pumpAndSettle();
      final button = find.text('Шепнуть…');
      if (party) {
        expect(button, findsNothing);
        return;
      }
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, 'Bora'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'bluekey');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.arrow_upward));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      expect(chat.messages.length, 2);
      for (final m in chat.messages) {
        expect(m.heardBy, ['b']);
      }
      expect(chat.messages.last.characterId, 'b');
      expect(chat.messages.last.text, 'understood');
      expect(find.text('🔒 Шёпот · Bora'), findsNWidgets(2));
      expect(find.text('Шепнуть · Bora'), findsNothing);
      for (final action in [
        'Regenerate (new variant)',
        'Continue (extend this message)',
      ]) {
        final count = requests.length;
        await tester.longPress(
          find.textContaining('understood', findRichText: true).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, action));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 2));
        expect(
          requests.length,
          count + 1,
          reason: '$action variants=${chat.messages.last.variants}',
        );
        expect(requests.last, contains('bluekey'));
        expect(chat.messages.last.heardBy, ['b']);
        expect(chat.messages.last.characterId, 'b');
      }
    });
  }
}

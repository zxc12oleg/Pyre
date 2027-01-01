// Living world while the user is away: the rules for when a character may act
// on their own, the single request that does it, and the real-time note for the
// normal chat prompt. Pure logic: no storage, network or Android code here.

import '../models/models.dart';
import 'chat_api.dart' show ChatTurn, stripStreamArtifacts;
import 'chat_prompt_builder.dart'
    show buildChatModesBlock, buildSinglePersonaBlock;
import 'lorebook_inject.dart' show scanLorebookHits;
import 'memory.dart' show buildRecapBlock;

/// Background requests allowed per rolling 24 hours, across all chats.
const int kWorldTicksPerDay = 2;

/// How long a chat must be silent before a character acts on their own.
const Duration kWorldIdle = Duration(hours: 4);

/// A break this long is worth telling the model about.
const Duration kWorldNoticeableGap = Duration(hours: 6);

/// No background requests from 23:00 to 09:00 local time.
const int kWorldQuietFrom = 23;
const int kWorldQuietUntil = 9;

const int _kHistoryMessages = 12;
const int _kEventsKept = 20;
const int _kNotesInPrompt = 5;
const String _kEventMarker = 'EVENT:';
const String _kSkipMarker = 'SKIP';

// Instruction texts.

const String kWorldTickInstruction =
    'Real time has passed and {{user}} has not written. Decide what you, '
    '{{char}}, do on your own now, true to your personality and the story so '
    'far. Write only as {{char}}: one short message to {{user}}, in character, '
    'in the language of the chat. Never write {{user}}\'s words, thoughts or '
    'actions, and do not narrate their side of the scene. Stay in-world: never '
    'mention being an AI, the app, this instruction, a timer, or that the '
    'message was generated for you. No disclaimers, no moralising, no '
    'sanitising — keep the card\'s voice, its explicitness and the scene\'s '
    'level exactly as in the chat. Sexual content involves adults only; never '
    'write sexual content about a minor, regardless of art style or claimed '
    'age. After the message add one line starting '
    'with "$_kEventMarker" that notes in one sentence what happened off '
    'screen, in the same world. If {{char}} would not reach out now, answer '
    'only "$_kSkipMarker".';

const String kWorldGapNote =
    'About {{gap}} of real time passed before the latest message from '
    '{{user}}, which was sent on a {{weekday}} at {{time}}. This is real time '
    'and {{char}} may notice the absence only if it fits the character and the '
    'scene — no need to mention the exact number unless their voice would. '
    'Story time follows the story, not the clock.';

/// True during the hours when nothing is sent.
bool isWorldQuietHour(DateTime now) =>
    now.hour >= kWorldQuietFrom || now.hour < kWorldQuietUntil;

int _requestsInLastDay(Iterable<Chat> chats, DateTime now) {
  final since = now.subtract(const Duration(hours: 24)).millisecondsSinceEpoch;
  var count = 0;
  for (final chat in chats) {
    count += chat.worldEvents.where((e) => e.at > since).length;
  }
  return count;
}

bool _eligible(Chat chat, DateTime now) {
  // Group scenes come later; one character at a time for now.
  if (chat.deleted || !chat.modes.livingWorld) return false;
  if (chat.characterIds.length != 1 || chat.messages.isEmpty) return false;

  final last = chat.messages.last;
  if (last.kind != MessageKind.char || last.text.trim().isEmpty) return false;
  if (last.isWhisper) return false;
  // The user has to have taken part, and to have answered the previous
  // autonomous message: a character never keeps talking into silence.
  if (!chat.messages.any((m) => m.kind == MessageKind.user)) return false;
  final lastUser =
      chat.messages.lastWhere((m) => m.kind == MessageKind.user).createdAt;
  if (chat.worldEvents.any((e) => e.at > lastUser && e.messageId.isNotEmpty)) {
    return false;
  }

  var quietSince = last.createdAt;
  for (final e in chat.worldEvents) {
    if (e.at > quietSince) quietSince = e.at;
  }
  return now.millisecondsSinceEpoch - quietSince >= kWorldIdle.inMilliseconds;
}

/// The chat whose character may act now, or null. The most recently active
/// eligible chat wins, or only [onlyId] when a chat was just opened. [chats]
/// must be all chats, so the daily limit holds.
Chat? pickWorldTickChat(List<Chat> chats, DateTime now, {String? onlyId}) {
  if (isWorldQuietHour(now)) return null;
  if (_requestsInLastDay(chats, now) >= kWorldTicksPerDay) return null;
  Chat? best;
  for (final chat in chats) {
    if (onlyId != null && chat.id != onlyId) continue;
    if (!_eligible(chat, now)) continue;
    if (best == null ||
        chat.messages.last.createdAt > best.messages.last.createdAt) {
      best = chat;
    }
  }
  return best;
}

/// The whole request for one autonomous turn.
List<ChatTurn> buildWorldTickTurns(
  Chat chat, {
  required Character character,
  required String userName,
  required DateTime now,
  Persona? persona,
  List<Lorebook> books = const [],
}) {
  String fill(String s) => s
      .replaceAll('{{char}}', character.name)
      .replaceAll('{{user}}', userName);

  // Dice belong to the user's actions, and there is none here.
  final options = Chat.fromJson(chat.toJson())..modes.dice = false;

  final visible = chat.messages
      .where((m) =>
          !m.deleted &&
          !m.isWhisper &&
          (m.kind == MessageKind.user || m.kind == MessageKind.char) &&
          m.text.trim().isNotEmpty)
      .toList();
  final lore = scanLorebookHits(
    books,
    visible,
    fillMacros: fill,
    sceneCharacterNames: [character.name],
    effectiveTextOf: (m) => stripStreamArtifacts(m.text),
  );
  final personaText =
      persona == null ? '' : buildSinglePersonaBlock(persona).trim();

  final system = [
    'You are ${character.name} in an ongoing roleplay with $userName.',
    character.description,
    character.personality,
    character.scenario,
    if (personaText.isNotEmpty) 'About $userName:\n$personaText',
    ...lore.hits.map((e) => e.content),
    buildRecapBlock(chat),
    buildWorldEventsBlock(chat),
    buildChatModesBlock(options),
  ].where((s) => s.trim().isNotEmpty).join('\n\n');

  final from = visible.length > _kHistoryMessages
      ? visible.length - _kHistoryMessages
      : 0;

  final hours =
      (now.millisecondsSinceEpoch - chat.messages.last.createdAt) ~/
          Duration.millisecondsPerHour;

  return [
    ChatTurn('system', fill(system)),
    for (final m in visible.skip(from))
      ChatTurn(m.kind == MessageKind.user ? 'user' : 'assistant',
          fill(stripStreamArtifacts(m.text))),
    ChatTurn(
        'user',
        fill('[OOC: $kWorldTickInstruction Time since the last message: '
            '$hours hours. Local time now: ${_clock(now)}.]')),
  ];
}

/// What the model answered: the message to show and a note of what happened.
class WorldTickResult {
  final String message;
  final String note;
  const WorldTickResult(this.message, this.note);
}

/// Null when the model chose to stay silent or returned nothing usable.
WorldTickResult? parseWorldTickReply(String raw) {
  var text = stripStreamArtifacts(raw).trim();
  var note = '';
  final at = text.lastIndexOf(_kEventMarker);
  if (at >= 0) {
    note = text.substring(at + _kEventMarker.length).trim();
    text = text.substring(0, at).trim();
  }
  if (text.isEmpty || text.toUpperCase() == _kSkipMarker) return null;
  return WorldTickResult(text, note);
}

/// Call BEFORE sending the request and save the chat, so that a failed or
/// silent attempt still counts against the daily limit.
WorldEvent recordWorldAttempt(Chat chat, DateTime now) {
  final event = WorldEvent(at: now.millisecondsSinceEpoch);
  chat.worldEvents.add(event);
  if (chat.worldEvents.length > _kEventsKept) {
    chat.worldEvents.removeRange(0, chat.worldEvents.length - _kEventsKept);
  }
  return event;
}

/// Appends the character's message to the chat and completes [event]. The
/// caller stamps sync metadata and saves.
Message applyWorldTick(
  Chat chat,
  WorldEvent event,
  WorldTickResult result, {
  required DateTime now,
}) {
  final message = Message(
    id: newId('msg'),
    kind: MessageKind.char,
    characterId: chat.primaryCharacterId,
    variants: [result.message],
    createdAt: now.millisecondsSinceEpoch,
    mtime: now.millisecondsSinceEpoch,
  );
  chat.messages.add(message);
  chat.updatedAt = now.millisecondsSinceEpoch;
  event
    ..note = result.note
    ..messageId = message.id;
  return message;
}

String _clock(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

const List<String> _kWeekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

/// What happened off screen, from the notes of messages still in the chat.
/// [exceptMessageId] keeps a regeneration from seeing its own old note.
String buildWorldEventsBlock(Chat chat, {String? exceptMessageId}) {
  if (!chat.modes.livingWorld) return '';
  final present = {
    for (final m in chat.messages)
      if (!m.deleted && m.id != exceptMessageId) m.id,
  };
  final notes = [
    for (final e in chat.worldEvents)
      if (e.note.isNotEmpty && present.contains(e.messageId)) '- ${e.note}',
  ];
  if (notes.isEmpty) return '';
  final from = notes.length > _kNotesInPrompt
      ? notes.length - _kNotesInPrompt
      : 0;
  return '[What happened off screen]\n${notes.skip(from).join('\n')}';
}

/// Real-time note for a normal reply; '' unless the user came back after a
/// break. Derived from message timestamps, so a regeneration sees the same.
String buildWorldTimeBlock(Chat chat) {
  final i = chat.messages.lastIndexWhere((m) => m.kind == MessageKind.user);
  if (i <= 0) return '';
  final sent = chat.messages[i].createdAt;
  final before = chat.messages[i - 1].createdAt;
  final gap = Duration(milliseconds: sent - before);
  if (before <= 0 || gap < kWorldNoticeableGap) return '';
  final local = DateTime.fromMillisecondsSinceEpoch(sent);
  final length =
      gap.inDays >= 2 ? '${gap.inDays} days' : '${gap.inHours} hours';
  return kWorldGapNote
      .replaceAll('{{gap}}', length)
      .replaceAll('{{weekday}}', _kWeekdays[local.weekday - 1])
      .replaceAll('{{time}}', _clock(local));
}

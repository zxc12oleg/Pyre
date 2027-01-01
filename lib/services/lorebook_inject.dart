// Lorebook gathering + keyword scanning for chat injection.
//
// Pure functions, no AppStore / BuildContext dependency. The chat
// completion builder calls these to:
//   1. Collect all bound lorebooks (per-chat + character + persona)
//   2. Scan the recent message window for keyword hits
//   3. Return the entries to inject into the prompt
//
// Wave CB.

import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../models/models.dart';

// ── Compiled keyword-RegExp cache ──────────────────────────────────────
//
// Audit 2026-06-05 (perf-at-scale, finding #5): every send/regen/continue
// re-scans all bound lorebooks, compiling a fresh RegExp per key per entry.
// A big world-info import (200+ entries, several keys each) means
// hundreds-to-thousands of `RegExp(...)` builds synchronously in the
// pre-send window. Keys change rarely (only on lorebook edit/import), so we
// memoize the compiled key RegExp keyed by (key, caseSensitive, wholeWords).
// Bounded so a pathological book can't grow it unbounded.
const _kKeyRegexCacheMax = 2048;
final Map<String, RegExp> _keyRegexCache = <String, RegExp>{};

// ── Russian keys ───────────────────────────────────────────────────────
//
// A Cyrillic key matches its declined forms: «замок» → «замка», «замками».
// This is a suffix list, not a morphological analyser: the word must start
// where the key starts and may only continue with a known ending.

final _cyrillic = RegExp(r'[а-яё]', caseSensitive: false);
final _russianWord = RegExp(r'^[а-яё]+$', caseSensitive: false);

/// Endings a dictionary form carries and loses when declined.
final _dictionaryEnding =
    RegExp(r'(ый|ий|ой|ая|яя|ое|ее|ые|ие|[аяоеыийь])$', caseSensitive: false);

const _endings = '(?:иями|ями|ами|ыми|ими|ией|ого|его|ому|ему|ьев|ьям|ьями|'
    'ов|ев|ей|ой|ою|ею|ом|ем|ам|ям|ах|ях|ым|им|ых|их|ый|ий|ая|яя|ое|ее|ые|ие|'
    'ую|юю|ию|ия|ии|ью|ья|ьи|[аяоеыиуюйь])';

/// Endings for one declension class. The full list above let «Лена» fire on
/// «лень» and «Катя» on «кат», so common classes get only their own forms.
/// A bare stem (genitive plural, «книг») is allowed for long stems only.
String _endingsFor(String dictionaryEnding, int stemLength) {
  final bare = stemLength >= 4 ? '?' : '';
  return switch (dictionaryEnding) {
    'а' => '(?:а|ы|и|е|у|ой|ою|ей|ею|ам|ами|ах)$bare',
    'я' => '(?:я|и|е|ю|ей|ею|ям|ями|ях|й|ь)$bare',
    'о' || 'е' => '(?:о|е|а|я|у|ю|ом|ем|ам|ям|ами|ями|ах|ях)$bare',
    'ь' => '(?:ь|я|ю|е|и|ем|ью|ей|ям|ями|ях)',
    'й' => '(?:й|я|ю|е|и|ем|ев|ям|ями|ях)',
    '' => '(?:а|у|ом|ем|е|ы|и|ов|ев|ей|ой|ам|ами|ах|ым|ых|ыми)?',
    // «герой» is a noun too: героя, героем.
    'ой' => '(?:$_endings|о(?:я|ю|е|и|ем|ев|ям|ями|ях))?',
    // Adjectives, plural keys and short words keep the permissive list.
    _ => '$_endings?',
  };
}

String _foldYo(String s) => s.replaceAll('ё', 'е').replaceAll('Ё', 'Е');

/// Forms the ending rules cannot build, keyed by the dictionary form (ё folded
/// to е). Each value is a pattern matching the extra forms in lower case.
const _irregularForms = <String, String>{
  // Fleeting vowel. -ок and -ец words are handled by rule below.
  'день': 'дн(?:я|ю|ем|е|и|ей|ям|ями|ях)',
  'пень': 'пн(?:я|ю|ем|е|и|ей|ям|ями|ях)',
  'камень': 'камн(?:я|ю|ем|е|и|ей|ям|ями|ях)',
  'корень': 'корн(?:я|ю|ем|е|и|ей|ям|ями|ях)',
  'ремень': 'ремн(?:я|ю|ем|е|и|ей|ям|ями|ях)',
  'парень': 'парн(?:я|ю|ем|е|и|ей|ям|ями|ях)',
  'огонь': 'огн(?:я|ю|ем|е|и|ей|ям|ями|ях)',
  'лев': 'льв(?:а|у|ом|е|ы|ов|ам|ами|ах|ица|ицы|ице|ицу|ицей)',
  'лед': 'льд(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'сон': 'сн(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'пес': 'пс(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'рот': 'рт(?:а|у|ом|ы|ов|ам|ами|ах)',
  'лоб': 'лб(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'мох': 'мх(?:а|у|ом|е|и|ов|ам|ами|ах)',
  'шов': 'шв(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'орел': 'орл(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'осел': 'осл(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'козел': 'козл(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'котел': 'котл(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'узел': 'узл(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'угол': 'угл(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'посол': 'посл(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'ветер': 'ветр(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'ковер': 'ковр(?:а|у|ом|е|ы|ов|ам|ами|ах)',
  'павел': 'павл(?:а|у|ом|е)',
  'заяц': 'зайц(?:а|у|ем|е|ы|ев|ам|ами|ах)',
  'палец': 'пальц(?:а|у|ем|е|ы|ев|ам|ами|ах)',
  // Genitive plural with an inserted vowel.
  'окно': 'окон',
  'сестра': 'сестер',
  'письмо': 'писем',
  'кольцо': 'колец',
  'земля': 'земель',
  'капля': 'капель',
  'деревня': 'деревень',
  'кукла': 'кукол',
  'игла': 'игл',
  'число': 'чисел',
  'кресло': 'кресел',
  'весло': 'весел',
  // Stem changes and suppletive plurals.
  'мать': 'матер(?:и|ью|ей|ям|ями|ях)',
  'дочь': 'дочер(?:и|ью|ей|ям|ьми|ями|ях)',
  'имя': 'имен(?:и|ем|а|ам|ами|ах)?',
  'время': 'времен(?:и|ем|а|ам|ами|ах)?',
  'знамя': 'знамен(?:и|ем|а|ам|ами|ах)?',
  'друг': 'друз(?:ья|ей|ьям|ьями|ьях)',
  'брат': 'брать(?:я|ев|ям|ями|ях)',
  'муж': 'муж(?:ья|ей|ьям|ьями|ьях)',
  'сын': 'сынов(?:ья|ей|ьям|ьями|ьях)',
  'человек': 'люд(?:и|ей|ям|ьми|ях)',
  'ребенок': 'дет(?:и|ей|ям|ьми|ях)',
  'ухо': 'уш(?:и|ей|ам|ами|ах)',
  'небо': 'небес(?:а|ам|ами|ах)?',
  'чудо': 'чудес(?:а|ам|ами|ах)?',
  'дерево': 'деревь(?:я|ев|ям|ями|ях)',
  'крыло': 'крыль(?:я|ев|ям|ями|ях)',
  'стул': 'стуль(?:я|ев|ям|ями|ях)',
  'хозяин': 'хозяе(?:в|ва|вам|вами|вах)',
  'господин': 'господ(?:а|ам|ами|ах)?',
};

/// The extra forms of [word], or null when the ending rules are enough.
String? _extraForms(String word) {
  final lower = word.toLowerCase();
  var forms = _irregularForms[lower];
  // кошка → кошек, белка → белок, копейка → копеек.
  if (forms == null && lower.length >= 4 && lower.endsWith('ка')) {
    final before = lower[lower.length - 3];
    final head = lower.substring(0, lower.length - 2);
    if ('йь'.contains(before)) {
      forms = '${head.substring(0, head.length - 1)}ек';
    } else if ('жшчщц'.contains(before)) {
      forms = '${head}ек';
    } else if (!'аеиоуыэюя'.contains(before)) {
      forms = '$head(?:о|е)к';
    }
  }
  if (forms == null) return null;
  // A case-sensitive «Павел» must still match «Павла». Suppletive forms start
  // with another letter, so swap the case of whatever comes first.
  final capital = word[0] != lower[0];
  return capital ? forms[0].toUpperCase() + forms.substring(1) : forms;
}

String _russianWordPattern(String word) {
  if (!_russianWord.hasMatch(word)) return RegExp.escape(word);
  final regular = _regularWordPattern(word);
  final extra = _extraForms(word);
  return extra == null ? regular : '(?:$regular|$extra)';
}

String _regularWordPattern(String word) {
  final ending = _dictionaryEnding.firstMatch(word);
  var stem = word;
  if (ending != null && ending.start >= 2) {
    stem = word.substring(0, ending.start);
  }
  // Fleeting vowel: замок → замк-, отец → отц-.
  final lower = word.toLowerCase();
  if (word.length >= 4 && (lower.endsWith('ок') || lower.endsWith('ец'))) {
    final head = word.substring(0, word.length - 2);
    final vowel = word[word.length - 2];
    final last = word[word.length - 1];
    return '$head(?:$vowel$last|$last$_endings)$_endings?';
  }
  // A short word whose vowel could not be cut (ending.start < 2) stays loose.
  final dictionary = ending == null
      ? ''
      : (stem == word ? null : ending[0]!.toLowerCase());
  return '$stem${dictionary == null ? '$_endings?' : _endingsFor(dictionary, stem.length)}';
}

String _russianPattern(String key, bool wholeWords) {
  if (!wholeWords) return RegExp.escape(key);
  final body = key.splitMapJoin(
    RegExp(r'[а-яё]+', caseSensitive: false),
    onMatch: (m) => _russianWordPattern(m[0]!),
    onNonMatch: (s) => s.isEmpty ? '' : RegExp.escape(s),
  );
  return '(?<![\\p{L}\\p{N}])$body(?![\\p{L}\\p{N}])';
}

RegExp _compileKeyCached(String key, bool caseSensitive, bool wholeWords) {
  // \x00 is never a valid key/flag char → unambiguous composite key.
  final cacheKey = '${caseSensitive ? 1 : 0}\x00${wholeWords ? 1 : 0}\x00$key';
  final hit = _keyRegexCache[cacheKey];
  if (hit != null) return hit;
  final RegExp re;
  if (_cyrillic.hasMatch(key)) {
    re = RegExp(_russianPattern(_foldYo(key), wholeWords),
        caseSensitive: caseSensitive, unicode: true);
  } else {
    final escaped = RegExp.escape(key);
    final pattern =
        wholeWords ? '(?<![A-Za-z0-9])$escaped(?![A-Za-z0-9])' : escaped;
    re = RegExp(pattern, caseSensitive: caseSensitive);
  }
  if (_keyRegexCache.length >= _kKeyRegexCacheMax) _keyRegexCache.clear();
  _keyRegexCache[cacheKey] = re;
  return re;
}

/// Test-only: number of distinct (key,caseSensitive,wholeWords) regexes cached.
@visibleForTesting
int get debugKeyRegexCacheSize => _keyRegexCache.length;

/// Test-only: drop the compiled keyword-RegExp cache.
@visibleForTesting
void debugClearKeyRegexCache() => _keyRegexCache.clear();

/// Combine the three sources of bound lorebooks for [chat] (per-chat,
/// character-bound, persona-bound) and resolve them to actual Lorebook
/// objects via [lookupBook]. Dedupes by id so a book bound to BOTH a
/// character and a persona doesn't double-inject.
///
/// For group chats with multiple characters in `chat.characterIds`,
/// EVERY member contributes their bound books — not just the current
/// responder. That matches user intuition: if Goku and Vegeta are both
/// in a chat and both carry the Dragon Ball lorebook, the book is
/// active regardless of who's responding.
///
/// [lookupBook] / [lookupCharacter] are passed as callbacks (rather
/// than an AppStore reference) so the function stays pure and unit-
/// testable without booting platform channels. In production these
/// resolve to `store.lorebookById` and `store.characterById`.
List<Lorebook> collectBoundLorebooks({
  required Chat chat,
  required Persona? persona,
  required Lorebook? Function(String id) lookupBook,
  required Character? Function(String id) lookupCharacter,
  String? responderId,
  // Persona party (2026-07-03, audit I-2): EVERY roster persona contributes
  // its bound books — the same "every member contributes" contract the
  // characters below have always had. Empty = classic single [persona],
  // byte-identical off-party.
  List<Persona> personaParty = const [],
}) {
  // Wave CD: per-chat attached books are ALWAYS additive — the user
  // explicitly attached them to this chat, the disabled-inherited list
  // doesn't affect them. Only inherited (char + persona) bindings are
  // subject to the override.
  final disabled = chat.disabledInheritedLorebookIds.toSet();
  final ids = <String>{...chat.attachedLorebookIds};
  final personas = personaParty.isNotEmpty ? personaParty : [?persona];
  for (final p in personas) {
    for (final id in p.lorebookIds) {
      if (!disabled.contains(id)) ids.add(id);
    }
  }
  final chatCharIds = chat.characterIds.isNotEmpty
      ? chat.characterIds
      : (responderId != null ? <String>[responderId] : const <String>[]);
  for (final cid in chatCharIds) {
    // Lorebook BINDINGS are live config, not frozen narrative content: read
    // them from the CURRENT library character when it exists, falling back to
    // the chat's frozen snapshot only for a snapshot-only member (library card
    // since deleted). This mirrors the persona path (always live) and fixes a
    // silent failure — a lorebook bound to a character AFTER a chat was created
    // never activated in that chat, because the snapshot was frozen (with an
    // empty/older `lorebookIds`) at creation and, being read FIRST, suppressed
    // the live binding. Narrative CONTENT (description/personality/scenario)
    // still reads snapshot-first at the assembly sites so an in-progress
    // roleplay isn't retroactively rewritten by later card edits — only the
    // binding list is taken live here.
    final source = lookupCharacter(cid) ?? chat.characterSnapshots[cid];
    if (source == null) continue;
    for (final id in source.lorebookIds) {
      if (!disabled.contains(id)) ids.add(id);
    }
  }
  return ids.map(lookupBook).whereType<Lorebook>().toList();
}

/// Result of [scanLorebookHits] — both the matching entries and a
/// human-readable trace of which entries fired and why. The trace is
/// used by the in-chat diagnostic badge so the user can SEE which
/// lorebook entries influenced a turn without inspecting prompts.
class LorebookScanResult {
  /// Entries that should be injected into the prompt, sorted by ASCENDING
  /// `order` (2026-07-13 fix #1 — ST semantics: higher order = later in the
  /// block = closer to the history = more model attention).
  final List<LoreEntry> hits;

  /// Diagnostic lines for the UI / debug log, one per fired entry.
  /// Format: `"book_name • entry_keys (reason)"` or
  /// `"book_name • constant entry"`.
  final List<String> trace;

  /// Total entries considered (across all books, enabled or not).
  /// Useful for the "scanned N entries, M fired" indicator.
  final int totalScanned;

  /// Disabled entries that were skipped — counted separately so the
  /// UI can warn the user if all their entries are off by mistake.
  final int skippedDisabled;

  const LorebookScanResult({
    required this.hits,
    required this.trace,
    required this.totalScanned,
    required this.skippedDisabled,
  });

  bool get isEmpty => hits.isEmpty;
}

/// Run keyword scanning across [books] using the last [window] message
/// texts from [messages] (defaults to 6 — same as the legacy inline
/// implementation). Returns the entries to inject plus a trace.
///
/// Matching rules:
///   - `entry.enabled == false` → skipped (counted in skippedDisabled)
///   - `entry.constant == true` → fires WITHOUT a keyword scan, but (lore
///     family fix #2, 2026-07-13) still subject to its own probability when
///     `useProbability` is set — SillyTavern semantics: an author who wrote
///     "constant, 30%" asked for a 30% ambient entry, not an always-on one.
///     Constant entries WITHOUT useProbability never consult the roller, so
///     seeded roll sequences (golden fixtures) are unchanged.
///   - otherwise: delegated to [evaluateLoreEntryTrigger] (primary
///     case-insensitive WORD-BOUNDARY match by default, plus optional
///     secondary-key selective logic + probability, all opt-in per entry)
///
/// [fillMacros], when provided, is applied to BOTH the scanned window text
/// and each key before matching (lore family fix #4, 2026-07-13): a key
/// written as `{{user}}` matched only the literal characters, and the raw
/// window still contained unresolved macros — so name-based keys silently
/// never fired. The caller supplies the same {{user}}/{{char}} filler the
/// prompt itself uses. Null = raw matching (older callers unchanged).
///
/// Final order (lore family fix #1, 2026-07-13): hits sorted by `order`
/// ASCENDING — higher order = LATER in the block = closer to the chat
/// history = more model attention. This is SillyTavern's insertion-order
/// semantics, which imported cards are authored against; the previous
/// descending sort put the author's most important entry FARTHEST from the
/// history, inverting the intent. Equal orders keep stable scan order.
LorebookScanResult scanLorebookHits(
  List<Lorebook> books,
  List<Message> messages, {
  int window = 6,
  Random? rng,
  String Function(String)? fillMacros,
  String? Function(Message m)? effectiveTextOf,
  List<String> sceneCharacterNames = const [],
}) {
  // Wave 1.1 (F3): keep the RAW (un-lowercased) window text. Case folding
  // now happens INSIDE the per-key match so a per-entry `caseSensitive`
  // override can opt out of it. Default behaviour (caseSensitive == null →
  // false) still folds case, identical to pre-1.1.
  //
  // Lore fix #3 (2026-07-13, minimal slice): [effectiveTextOf] lets the
  // caller give the scan the SAME view of a message the prompt gets — null
  // = message excluded entirely (the in-flight stream slot, a greeting
  // hidden behind another variant), otherwise its effective text (e.g. char
  // turns with `<think>` reasoning stripped). Without it the scan fired on
  // chain-of-thought and hidden-branch text that never reaches the model.
  // Null callback = raw scan (older callers byte-identical).
  final rawWindow = messages.reversed
      .map((m) => effectiveTextOf == null ? m.text : effectiveTextOf(m))
      .where((t) => t != null)
      .take(window)
      .map((t) => t!)
      .join(' ');
  final windowText = fillMacros == null ? rawWindow : fillMacros(rawWindow);
  // Lore fix #5 (2026-07-13, community request — ST characterFilter parity):
  // pre-fold the scene's character names once for the per-entry gate below.
  final sceneNamesFolded =
      sceneCharacterNames.map((n) => n.trim().toLowerCase()).toSet();
  final roller = rng ?? Random();
  final hits = <LoreEntry>[];
  final trace = <String>[];
  var totalScanned = 0;
  var skippedDisabled = 0;
  for (final book in books) {
    for (final e in book.entries) {
      totalScanned++;
      if (!e.enabled) {
        skippedDisabled++;
        continue;
      }
      // Lore fix #5: per-entry character filter — applies to constant and
      // keyword entries alike (ST semantics). Matched by NAME,
      // case-insensitive. When the caller supplies no scene names (older
      // callers), a filtered entry stays fail-OPEN so nothing silently
      // vanishes from surfaces that haven't been wired yet.
      if (e.characterFilterNames.isNotEmpty && sceneNamesFolded.isNotEmpty) {
        final filterFolded = e.characterFilterNames
            .map((n) => n.trim().toLowerCase())
            .toSet();
        final overlaps = filterFolded.intersection(sceneNamesFolded).isNotEmpty;
        final allowed = e.characterFilterExclude ? !overlaps : overlaps;
        // NOTE: no trace line here — `trace` is strictly index-aligned with
        // `hits` (the final sort reorders both in lockstep), so only FIRING
        // entries may append to it. A filtered-out entry skips silently,
        // exactly like `skippedDisabled` and failed keyword matches do.
        if (!allowed) continue;
      }
      if (e.constant) {
        // Fix #2 (2026-07-13): constant entries honour their OWN probability
        // — same gate semantics as evaluateLoreEntryTrigger (<=0 never,
        // <100 roll, >=100 always). The roller is consulted ONLY when
        // useProbability is on, so existing constant entries (and seeded
        // golden fixtures) behave byte-identically.
        if (e.useProbability) {
          final p = e.probability;
          if (p <= 0) {
            continue;
          }
          if (p < 100) {
            final value = roller.nextInt(100); // 0..99
            if (value >= p) {
              continue;
            }
            hits.add(e);
            trace.add(
                '${book.name} • constant entry (probability roll $value < $p%)');
            continue;
          }
        }
        hits.add(e);
        trace.add('${book.name} • constant entry');
        continue;
      }
      final decision = evaluateLoreEntryTrigger(
        windowText,
        e,
        roll: (max) => roller.nextInt(max),
        fillMacros: fillMacros,
      );
      if (decision.triggered) {
        hits.add(e);
        trace.add('${book.name} • ${decision.reason}');
      }
    }
  }
  // Wave 1.1 fix (H-9): DETERMINISTIC, STABLE injection order. Dart's
  // `List.sort` is NOT a stable sort, so for the overwhelmingly common
  // all-`order:0` case (every hand-made entry — `order` is import-only) the
  // build-to-build sequence was implementation-defined. We sort an INDEX
  // list by `order`, tie-breaking on the original index ASCENDING, so
  // equal-order entries inject in a fixed, documented sequence (scan order)
  // every time. `trace` is reordered in lockstep.
  //
  // Lore family fix #1 (2026-07-13, Codex-confirmed audit finding): the sort
  // is now ASCENDING — higher `order` = LATER in the assembled block =
  // closest to the chat history = most model attention. The previous
  // DESCENDING sort ("higher = appears first") inverted SillyTavern's
  // insertion-order semantics, so imported cards' most important entries
  // landed farthest from the history. All-equal-order books (every
  // hand-made entry) are byte-identical either way.
  final idx = List<int>.generate(hits.length, (i) => i);
  idx.sort((a, b) {
    final byOrder = hits[a].order.compareTo(hits[b].order); // asc
    if (byOrder != 0) return byOrder;
    return a.compareTo(b); // stable tie-break: original scan order
  });
  final sortedHits = [for (final i in idx) hits[i]];
  final sortedTrace = [for (final i in idx) trace[i]];
  return LorebookScanResult(
    hits: sortedHits,
    trace: sortedTrace,
    totalScanned: totalScanned,
    skippedDisabled: skippedDisabled,
  );
}

/// Outcome of [evaluateLoreEntryTrigger] — whether the entry fires plus a
/// short human-readable reason for the diagnostic trace.
class LoreTriggerDecision {
  final bool triggered;
  final String reason;
  const LoreTriggerDecision(this.triggered, this.reason);
}

/// Wave 1.1 (F3): pure per-entry trigger decision for a NON-constant,
/// ENABLED entry. (Constant + disabled handling stays in [scanLorebookHits]
/// because they short-circuit the scan and the trace wording differs.)
///
/// Logic, layered so that the pre-1.1 path is byte-for-byte unchanged:
///   1. Primary match — at least one of [LoreEntry.keys] is present in
///      [text], using the entry's case/whole-word overrides (defaulting to
///      case-insensitive whole-word, today's behaviour). No primary match →
///      never fires.
///   2. Selective logic — ONLY when [LoreEntry.secondaryKeys] is non-empty,
///      combine the secondary presence with the primary match per
///      [LoreEntry.selectiveLogic]. Empty secondary keys → primary decides
///      alone (unchanged from today).
///   3. Probability — ONLY when [LoreEntry.useProbability] is true, roll
///      `roll(100)` (0..99) and fire iff `roll < probability`. `>= 100`
///      always fires, `<= 0` never. When useProbability is false the entry
///      always fires on a logic match (unchanged from today).
///
/// [roll] is injected for deterministic tests; production passes a real
/// `Random().nextInt`. It is only consulted when probability would actually
/// gate the result, so a pure-match test never needs to supply it.
LoreTriggerDecision evaluateLoreEntryTrigger(
  String text,
  LoreEntry entry, {
  int Function(int max)? roll,
  String Function(String)? fillMacros,
}) {
  final caseSensitive = entry.caseSensitive ?? false;
  final wholeWords = entry.matchWholeWords ?? true;
  // Lore family fix #4 (2026-07-13): expand {{user}}/{{char}} in the KEY
  // before matching — a key authored as `{{user}}` used to match only the
  // literal braces, never the persona's name. The expanded key is what feeds
  // the compile cache, so a persona change naturally re-keys the cache.
  String expandKey(String k) => fillMacros == null ? k : fillMacros(k);

  String? matchedKey;
  for (final k in entry.keys) {
    if (k.isEmpty) continue;
    if (_keyMatches(text, expandKey(k),
        caseSensitive: caseSensitive, wholeWords: wholeWords)) {
      matchedKey = k;
      break;
    }
  }
  if (matchedKey == null) {
    return const LoreTriggerDecision(false, 'no primary key matched');
  }

  // Selective logic on secondary keys (only when present).
  var reason = 'matched `$matchedKey`';
  final secondaries =
      entry.secondaryKeys.where((s) => s.isNotEmpty).toList(growable: false);
  if (secondaries.isNotEmpty) {
    final present = <String>[];
    final absent = <String>[];
    for (final s in secondaries) {
      if (_keyMatches(text, expandKey(s),
          caseSensitive: caseSensitive, wholeWords: wholeWords)) {
        present.add(s);
      } else {
        absent.add(s);
      }
    }
    final bool selectivePass;
    switch (entry.selectiveLogic) {
      case LoreSelectiveLogic.andAny:
        selectivePass = present.isNotEmpty;
        break;
      case LoreSelectiveLogic.andAll:
        selectivePass = absent.isEmpty;
        break;
      case LoreSelectiveLogic.notAny:
        selectivePass = present.isEmpty;
        break;
      case LoreSelectiveLogic.notAll:
        selectivePass = absent.isNotEmpty;
        break;
    }
    if (!selectivePass) {
      return LoreTriggerDecision(
        false,
        'primary `$matchedKey` matched but secondary logic '
        '(${entry.selectiveLogic.name}) failed',
      );
    }
    reason = 'matched `$matchedKey` + secondary (${entry.selectiveLogic.name})';
  }

  // Probability gate (only when explicitly enabled).
  if (entry.useProbability) {
    final p = entry.probability;
    if (p <= 0) {
      return const LoreTriggerDecision(false, 'probability 0% — skipped');
    }
    if (p < 100) {
      final rollFn = roll ?? Random().nextInt;
      final value = rollFn(100); // 0..99
      if (value >= p) {
        return LoreTriggerDecision(
            false, 'probability roll $value >= $p% — skipped');
      }
      reason = '$reason (probability roll $value < $p%)';
    }
    // p >= 100 → always fire.
  }

  return LoreTriggerDecision(true, reason);
}

/// Wave CY.18.255 (FIX 4): word-boundary keyword match.
///
/// The previous logic did a raw case-insensitive substring `contains`, so a
/// short key like "Al" fired inside "always" / "normal" — over-injecting
/// the lore entry on unrelated text. We now require the key NOT to be
/// flanked by alphanumerics on either side, i.e. it must sit at a word
/// boundary.
///
/// Threshold choice: applied to ALL keys, not just short ones. Word-
/// boundary matching is strictly safer for short keys (the false-positive
/// class) and stays correct for longer / multi-word keys — "Sunken Gate"
/// still matches "...the Sunken Gate..." because the boundary check only
/// guards the OUTER edges (spaces inside the key match literally). Keeping
/// it uniform avoids a surprising cliff where a 3-char key behaves
/// differently from a 4-char one, and it matches the chara_card_v2 /
/// SillyTavern whole-word convention.
///
/// Implementation: `(?<![A-Za-z0-9])KEY(?![A-Za-z0-9])` with the key escaped.
/// Lookarounds (not `\b`) so keys that START or END with a non-word character
/// — punctuation, emoji, CJK — still match (a bare `\b` would wrongly fail
/// there, since `\b` needs a word char on one side).
///
/// Wave 1.1 (F3): generalised from the old `_keyMatchesAtWordBoundary` to
/// honour per-entry overrides. The DEFAULTS reproduce the pre-1.1 path
/// exactly:
///   - [caseSensitive] `false` → `caseSensitive: false` regex (today).
///   - [wholeWords] `true` → the boundary lookarounds (today).
/// When [wholeWords] is false the key matches anywhere (raw substring /
/// `contains`-style) — the old short-key over-matching behaviour, opted into
/// deliberately per entry.
bool _keyMatches(
  String text,
  String key, {
  bool caseSensitive = false,
  bool wholeWords = true,
}) {
  // Reuse a cached compiled RegExp for this (key, caseSensitive, wholeWords)
  // — the scan recompiles per key per entry per prompt build otherwise.
  return _compileKeyCached(key, caseSensitive, wholeWords)
      .hasMatch(_cyrillic.hasMatch(key) ? _foldYo(text) : text);
}

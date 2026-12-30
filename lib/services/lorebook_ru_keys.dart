// Adds Russian trigger keys to a lorebook with the user's own model.
//
// Only keys change: entry text stays as it is, and the original keys stay.
// Declensions are handled at match time (lorebook_inject.dart), so the model
// is asked for dictionary forms only.

import 'dart:convert';

import '../models/models.dart';
import 'chat_api.dart';

const _batchSize = 20;

const _system =
    'You translate lorebook trigger keywords into Russian. You get a JSON '
    'object: id -> {"keys": [...], "context": "..."}. For each id return the '
    'Russian words a user would type to mention the same thing: dictionary '
    'form (nominative singular), synonyms only if really common, proper names '
    'transliterated the usual Russian way. Skip generic words that would fire '
    'on any message. Never translate {{user}} or {{char}}. Reply with JSON '
    'only: id -> [strings].';

typedef KeyCompleter = Future<String> Function(List<ChatTurn> messages);

/// Parses the model reply; tolerates code fences and chatter around the JSON.
Map<String, List<String>> parseRussianKeys(String reply) {
  final start = reply.indexOf('{');
  final end = reply.lastIndexOf('}');
  if (start < 0 || end <= start) {
    throw const FormatException('The model did not return JSON.');
  }
  final data = jsonDecode(reply.substring(start, end + 1));
  if (data is! Map) throw const FormatException('Expected a JSON object.');
  final cyrillic = RegExp(r'[а-яё]', caseSensitive: false);
  return {
    for (final e in data.entries)
      if (e.value is List)
        '${e.key}': [
          for (final k in e.value as List)
            if (k is String && cyrillic.hasMatch(k)) k.trim(),
        ],
  };
}

List<String> _merge(List<String> old, List<String> added) {
  final seen = {for (final k in old) k.toLowerCase()};
  return [
    ...old,
    for (final k in added)
      if (seen.add(k.toLowerCase())) k,
  ];
}

/// Appends Russian keys to every keyed entry. All batches are translated
/// before anything is modified, so a failure leaves the book untouched.
/// Returns the number of entries that got new keys.
///
/// Secondary keys are extended only for the "any" logics: adding synonyms to
/// an "all" list would demand both languages at once.
Future<int> addRussianKeys(Lorebook book, KeyCompleter complete) async {
  final targets = [
    for (final e in book.entries)
      if (e.keys.isNotEmpty) e,
  ];
  final replies = <String, List<String>>{};
  for (var i = 0; i < targets.length; i += _batchSize) {
    final request = <String, Object>{};
    for (var j = i; j < i + _batchSize && j < targets.length; j++) {
      final e = targets[j];
      final text = e.content;
      final context =
          text.length > 200 ? text.substring(0, 200) : text;
      request['$j'] = {'keys': e.keys, 'context': context};
      if (_extendsSecondary(e)) {
        request['s$j'] = {'keys': e.secondaryKeys, 'context': context};
      }
    }
    final reply = await complete([
      ChatTurn('system', _system),
      ChatTurn('user', jsonEncode(request)),
    ]);
    replies.addAll(parseRussianKeys(reply));
  }

  var changed = 0;
  for (var i = 0; i < targets.length; i++) {
    final e = targets[i];
    final before = e.keys.length + e.secondaryKeys.length;
    e.keys = _merge(e.keys, replies['$i'] ?? const []);
    if (_extendsSecondary(e)) {
      e.secondaryKeys = _merge(e.secondaryKeys, replies['s$i'] ?? const []);
    }
    if (e.keys.length + e.secondaryKeys.length > before) changed++;
  }
  return changed;
}

bool _extendsSecondary(LoreEntry e) =>
    e.secondaryKeys.isNotEmpty &&
    (e.selectiveLogic == LoreSelectiveLogic.andAny ||
        e.selectiveLogic == LoreSelectiveLogic.notAny);

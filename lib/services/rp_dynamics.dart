import '../models/models.dart';

/// Combine independent per-chat options with the user's one-shot direction.
/// Keep the original Guide unchanged when the chat has no active options.
String? rpDirection(
  Chat chat, {
  required String? responderId,
  String? inFlightId,
  String? guide,
}) {
  final modes = chat.modes;
  final lines = <String>[];
  if (modes.initiative == 'reserved') {
    lines.add(
      'Stay in character. React to the current beat and leave the next major move to the player.',
    );
  } else if (modes.initiative == 'leading') {
    lines.add(
      'Take initiative in character through a concrete choice or action. Leave the player’s response to them.',
    );
  }
  if (modes.livingWorld) {
    lines.add(
      'Let established events and offscreen plans progress as story time passes. When relevant, show a consequence the viewpoint character can perceive. Respect the scene pace and keep private motives hidden.',
    );
  }
  if (modes.antiRepeat) {
    final replies = chat.messages.reversed
        .where(
          (m) =>
              m.kind == MessageKind.char &&
              !m.isWhisper &&
              !m.deleted &&
              m.id != inFlightId &&
              (m.characterId == responderId ||
                  (m.characterId == null && chat.characterIds.length <= 1)) &&
              m.text.trim().isNotEmpty,
        )
        .take(6);
    final echoes = _echoes(replies);
    if (echoes.isNotEmpty) {
      lines.add(
        'Vary repeated openings and gestures while keeping the character’s voice. Avoid these overused phrases: ${echoes.join(', ')}.',
      );
    }
  }
  if (lines.isEmpty) return guide;
  if (guide != null && guide.trim().isNotEmpty) lines.add(guide);
  return lines.join('\n');
}

final _word = RegExp(r'[\p{L}\p{M}]+', unicode: true);

/// Count each phrase at most once per reply. Prefer longer matches and
/// avoid filling the prompt with overlapping fragments of one sentence.
List<String> _echoes(Iterable<Message> replies) {
  final counts = <String, int>{};
  for (final m in replies) {
    final words = _word
        .allMatches(m.text.toLowerCase().replaceAll('ё', 'е'))
        .take(250)
        .map((w) => w[0]!)
        .toList();
    final seen = <String>{};
    for (var n = 5; n >= 2; n--) {
      for (var i = 0; i + n <= words.length; i++) {
        if (n == 2 && i != 0) break;
        final phrase = words.sublist(i, i + n).join(' ');
        if (phrase.length >= 8 && phrase.length <= 64 && seen.add(phrase)) {
          counts[phrase] = (counts[phrase] ?? 0) + 1;
        }
      }
    }
  }
  final candidates = counts.keys.where((s) => counts[s]! >= 2).toList()
    ..sort((a, b) {
      final frequency = counts[b]!.compareTo(counts[a]!);
      if (frequency != 0) return frequency;
      final length = b.length.compareTo(a.length);
      return length != 0 ? length : a.compareTo(b);
    });
  final chosen = <String>[];
  for (final s in candidates) {
    final words = s.split(' ').toSet();
    if (chosen.any((old) => old.split(' ').where(words.contains).length >= 2)) {
      continue;
    }
    chosen.add('“$s”');
    if (chosen.length == 3) break;
  }
  return chosen;
}

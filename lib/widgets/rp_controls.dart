import 'package:flutter/material.dart';
import '../models/models.dart';

class PaceChoices extends StatelessWidget {
  final ValueChanged<String> onPick;
  const PaceChoices({super.key, required this.onPick});

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 6,
    children: [
      for (final option in const {
        'Помедленнее':
            'Slow down and stay with this moment. Explore a small detail without skipping ahead.',
        'Смелее':
            'Make a bolder move in character, leaving the player free to respond.',
        'Смени обстановку':
            'Introduce a natural change of surroundings or an opening to move elsewhere. Let the player decide how to respond.',
      }.entries)
        ActionChip(
          label: Text(option.key),
          onPressed: () => onPick(option.value),
        ),
    ],
  );
}

Future<void> showRpControls(
  BuildContext context,
  ChatModes modes,
  VoidCallback save,
) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => StatefulBuilder(
    builder: (context, refresh) {
      void change(VoidCallback update) {
        refresh(update);
        save();
      }

      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(title: Text('Динамика этого чата')),
              SwitchListTile(
                title: const Text('Меньше повторов'),
                value: modes.antiRepeat,
                onChanged: (v) => change(() => modes.antiRepeat = v),
              ),
              SwitchListTile(
                title: const Text('Живой мир'),
                value: modes.livingWorld,
                onChanged: (v) => change(() => modes.livingWorld = v),
              ),
              const ListTile(title: Text('Инициатива персонажа')),
              Wrap(
                spacing: 6,
                children: [
                  for (final item in const {
                    'reserved': 'Сдержанно',
                    '': 'По карточке',
                    'leading': 'Берёт инициативу',
                  }.entries)
                    ChoiceChip(
                      label: Text(item.value),
                      selected: modes.initiative == item.key,
                      onSelected: (_) =>
                          change(() => modes.initiative = item.key),
                    ),
                ],
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      );
    },
  ),
);

// Venice image generation settings.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/image_gen.dart';
import '../services/secure_keys.dart';
import '../state/app_store.dart';

const _ratios = ['1:1', '3:4', '4:3', '9:16', '16:9'];

class ImageGenScreen extends StatefulWidget {
  const ImageGenScreen({super.key});

  @override
  State<ImageGenScreen> createState() => _ImageGenScreenState();
}

class _ImageGenScreenState extends State<ImageGenScreen> {
  final _key = TextEditingController();
  List<VeniceImageModel> _models = const [];
  String _status = '';

  @override
  void initState() {
    super.initState();
    SecureKeys.read(imageGenKeySlot).then((k) {
      if (!mounted) return;
      _key.text = k;
      if (k.isNotEmpty) _loadModels();
    });
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _loadModels() async {
    final key = _key.text.trim();
    setState(() => _status = 'Loading models…');
    try {
      if (!await SecureKeys.tryWrite(imageGenKeySlot, key)) {
        throw Exception('Could not save the key on this device.');
      }
      final models = await listImageModels(key);
      if (!mounted) return;
      setState(() {
        _models = models;
        _status = '${models.length} models available.';
      });
    } catch (e) {
      if (mounted) setState(() => _status = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AppStore>();
    final s = store.imageGenSettings;
    VeniceImageModel? current;
    for (final m in _models) {
      if (m.id == s.model) current = m;
    }
    final ratios = current != null && current.aspectRatios.isNotEmpty
        ? current.aspectRatios
        : _ratios;
    void save(VeniceImageModel? m, String ratio, {bool? safeMode}) =>
        store.updateImageGenSettings(ImageGenSettings(
          model: m?.id ?? s.model,
          aspectRatio: ratio,
          safeMode: safeMode ?? s.safeMode,
          usesAspectRatio: m?.aspectRatios.isNotEmpty ?? s.usesAspectRatio,
          promptLimit: m?.promptLimit ?? s.promptLimit,
          styleReferences: m?.styleReferences ?? s.styleReferences,
          looks: s.looks,
        ));

    return Scaffold(
      appBar: AppBar(title: const Text('Image generation')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _key,
            obscureText: true,
            decoration: const InputDecoration(labelText: 'Venice API key'),
          ),
          const SizedBox(height: 8),
          FilledButton(
              onPressed: _loadModels,
              child: const Text('Save key and load models')),
          if (_status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(_status),
            ),
          if (_models.isNotEmpty)
            DropdownButtonFormField<String>(
              key: ValueKey(current?.id),
              initialValue: current?.id,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Model'),
              items: [
                for (final m in _models)
                  DropdownMenuItem(value: m.id, child: Text(m.id)),
              ],
              onChanged: (id) {
                final m = _models.firstWhere((m) => m.id == id);
                final keep = m.aspectRatios.isEmpty ||
                    m.aspectRatios.contains(s.aspectRatio);
                save(m, keep ? s.aspectRatio : m.aspectRatios.first);
              },
            ),
          if (s.model.isNotEmpty)
            DropdownButtonFormField<String>(
              key: ValueKey('${s.model} ${s.aspectRatio}'),
              initialValue:
                  ratios.contains(s.aspectRatio) ? s.aspectRatio : null,
              decoration: const InputDecoration(labelText: 'Aspect ratio'),
              items: [
                for (final r in ratios)
                  DropdownMenuItem(value: r, child: Text(r)),
              ],
              onChanged: (r) => save(current, r!),
            ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Venice safe mode'),
            subtitle: const Text('Keep scene descriptions safe for work and '
                'ask Venice to blur adult images.'),
            value: s.safeMode,
            onChanged: (value) => save(null, s.aspectRatio, safeMode: value),
          ),
          const Text('Long-press a chat message and pick "Draw this scene".'),
        ],
      ),
    );
  }
}

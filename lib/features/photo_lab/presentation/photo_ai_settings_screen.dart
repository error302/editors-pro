import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/openai_photo_suggestions.dart';
import '../data/photo_recipe.dart';

class PhotoAiSettingsScreen extends ConsumerStatefulWidget {
  const PhotoAiSettingsScreen({super.key});

  @override
  ConsumerState<PhotoAiSettingsScreen> createState() =>
      _PhotoAiSettingsScreenState();
}

class _PhotoAiSettingsScreenState extends ConsumerState<PhotoAiSettingsScreen> {
  final _model = TextEditingController();
  final _key = TextEditingController();
  String? _savedModel;
  String? _status;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _perform(() async {
      _savedModel =
          await ref.read(openAiPhotoSuggestionsProvider).configuredModel();
      if (mounted) _model.text = _savedModel ?? '';
    });
  }

  @override
  void dispose() {
    _key.dispose();
    _model.dispose();
    super.dispose();
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      await action();
    } on PhotoSuggestionException catch (error) {
      _status = error.message;
    } on FormatException catch (error) {
      _status = error.message;
    } catch (_) {
      _status = 'Could not access the secure settings on this device.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = ref.read(openAiPhotoSuggestionsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('SmartEdit settings')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            Text('OpenAI', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            const Text(
              'OpenAI receives your request and the relevant color values or clip timing. '
              'Your media stays on this device. Requests use your account and may incur charges.',
            ),
            const SizedBox(height: 20),
            TextField(
              controller: _model,
              enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Model ID'),
              autocorrect: false,
              enableSuggestions: false,
              maxLength: 100,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _key,
              enabled: !_busy,
              decoration: InputDecoration(
                labelText: _savedModel == null ? 'API key' : 'Replace API key',
              ),
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.visiblePassword,
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  onPressed: _busy
                      ? null
                      : () => _perform(() async {
                            await provider.save(
                                model: _model.text, apiKey: _key.text);
                            if (!mounted) return;
                            ref.invalidate(openAiPhotoModelProvider);
                            _key.clear();
                            _savedModel = _model.text.trim();
                            _status = 'Credentials saved on this device.';
                          }),
                  child: const Text('Save credentials'),
                ),
                if (_savedModel != null) ...[
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _perform(() async {
                              await provider.propose(
                                  'Make the image slightly brighter.',
                                  const PhotoRecipe());
                              _status =
                                  'The configured model returned a valid photo edit.';
                            }),
                    child: const Text('Test connection'),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => _perform(() async {
                              await provider.forget();
                              if (!mounted) return;
                              ref.invalidate(openAiPhotoModelProvider);
                              _key.clear();
                              _model.clear();
                              _savedModel = null;
                              _status = 'Credentials removed from this device.';
                            }),
                    child: const Text('Remove credentials'),
                  ),
                ],
              ],
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_status case final message?)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(liveRegion: true, child: Text(message)),
              ),
          ],
        ),
      ),
    );
  }
}

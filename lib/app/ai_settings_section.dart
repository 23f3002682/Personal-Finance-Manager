/// Settings section for configuring optional Gemini AI key and model selection.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/security/secret_store.dart';
import '../features/ai/domain/ai_client.dart';
import 'ai_services.dart';
import 'ai_usage_tile.dart';
import 'app_services.dart';

/// Fixed user-facing message for each [AiErrorCode].
String aiErrorMessage(AiErrorCode code) => switch (code) {
  AiErrorCode.noKey => 'Enter your Gemini API key first.',
  AiErrorCode.noModel => 'Choose a model first.',
  AiErrorCode.offline => 'No internet connection.',
  AiErrorCode.timeout => 'Gemini took too long to answer.',
  AiErrorCode.quota => 'Gemini quota reached. Try again later.',
  AiErrorCode.unauthorized => 'Gemini did not accept this key.',
  AiErrorCode.refused => 'Gemini declined this request.',
  AiErrorCode.malformed => "Gemini's answer could not be read.",
  AiErrorCode.server => 'Gemini is having problems. Try again later.',
};

/// Optional Gemini AI settings widget embedded inside [SettingsScreen].
class AiSettingsSection extends ConsumerStatefulWidget {
  /// Creates the AI settings section bound to [services].
  const AiSettingsSection({super.key, required this.services});

  /// Local application services for settings and secret storage.
  final AppServices services;

  @override
  ConsumerState<AiSettingsSection> createState() => _AiSettingsSectionState();
}

class _AiSettingsSectionState extends ConsumerState<AiSettingsSection> {
  final _keyController = TextEditingController();
  bool _loaded = false;
  bool _busy = false;
  bool _enabled = false;
  bool _hasKey = false;
  bool _editingKey = false;
  String? _model;
  List<String> _models = const [];
  String? _status;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final enabled = await widget.services.settings.aiEnabled();
      final model = await widget.services.settings.aiModel();
      final hasKey = await ref.read(hasGeminiApiKeyProvider.future);
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _enabled = enabled;
        _model = model;
        _hasKey = hasKey;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _error = aiErrorMessage(AiErrorCode.malformed);
      });
    }
  }

  Future<void> _toggleEnabled(bool value) async {
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      await widget.services.settings.setAiEnabled(value);
      ref.invalidate(aiClientProvider);
      if (!mounted) return;
      setState(() => _enabled = value);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = aiErrorMessage(AiErrorCode.malformed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveKey() async {
    final entered = _keyController.text.trim();
    if (entered.isEmpty) {
      setState(() {
        _error = aiErrorMessage(AiErrorCode.noKey);
        _status = null;
      });
      return;
    }
    _keyController.clear();
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      await widget.services.secrets.write(SecretNames.geminiApiKey, entered);
      ref.invalidate(hasGeminiApiKeyProvider);
      ref.invalidate(aiClientProvider);
      if (!mounted) return;
      setState(() {
        _hasKey = true;
        _editingKey = false;
        _status = 'Key saved.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = aiErrorMessage(AiErrorCode.noKey));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeKey() async {
    _keyController.clear();
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      await widget.services.secrets.delete(SecretNames.geminiApiKey);
      await widget.services.settings.setAiModel(null);
      ref.invalidate(hasGeminiApiKeyProvider);
      ref.invalidate(aiClientProvider);
      if (!mounted) return;
      setState(() {
        _hasKey = false;
        _editingKey = false;
        _model = null;
        _models = const [];
        _status = 'Key removed.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = aiErrorMessage(AiErrorCode.malformed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _checkKeyAndLoadModels() async {
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      final client = await ref.read(aiClientProvider.future);
      if (client == null) {
        final hasKey = await ref.read(hasGeminiApiKeyProvider.future);
        if (!mounted) return;
        setState(() {
          _error = hasKey
              ? 'Turn on "Use Gemini to read statement layouts" first.'
              : aiErrorMessage(AiErrorCode.noKey);
        });
        return;
      }
      final models = await client.listModels();
      if (!mounted) return;
      setState(() {
        _models = models;
        if (_model != null && !models.contains(_model)) {
          _model = null;
        }
        _status = models.isEmpty
            ? 'No compatible models returned.'
            : 'Loaded ${models.length} models.';
      });
    } on AiException catch (error) {
      if (!mounted) return;
      setState(() => _error = aiErrorMessage(error.code));
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = aiErrorMessage(AiErrorCode.malformed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _selectModel(String? model) async {
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      await widget.services.settings.setAiModel(model);
      ref.invalidate(aiClientProvider);
      if (!mounted) return;
      setState(() => _model = model);
    } catch (_) {
      if (!mounted) return;
      setState(() => _error = aiErrorMessage(AiErrorCode.malformed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dropdownOptions = <String>[
      ..._models,
      if (_model != null && !_models.contains(_model)) _model!,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('AI (optional)', style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        const Text(
          'Only masked text is sent, and only when you confirm it. Your key stays on this device.',
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Use Gemini to read statement layouts'),
          value: _enabled,
          onChanged: !_loaded || _busy ? null : _toggleEnabled,
        ),
        const SizedBox(height: 8),
        if (_hasKey && !_editingKey)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              const Text('Key saved'),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _editingKey = true;
                        _error = null;
                        _status = null;
                      }),
                child: const Text('Replace'),
              ),
              TextButton(
                onPressed: _busy ? null : _removeKey,
                child: const Text('Remove'),
              ),
            ],
          )
        else
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _keyController,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                    labelText: 'Gemini API key',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _busy ? null : _saveKey,
                child: const Text('Save key'),
              ),
              if (_hasKey && _editingKey) ...[
                const SizedBox(width: 4),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () {
                          _keyController.clear();
                          setState(() => _editingKey = false);
                        },
                  child: const Text('Cancel'),
                ),
              ],
            ],
          ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: !_loaded || _busy ? null : _checkKeyAndLoadModels,
            child: const Text('Check key and load models'),
          ),
        ),
        const SizedBox(height: 12),
        if (dropdownOptions.isEmpty)
          const Text('Choose a model')
        else
          DropdownButtonFormField<String>(
            key: ValueKey('ai-model-${_model ?? ''}-${dropdownOptions.length}'),
            initialValue: _model,
            isExpanded: true,
            hint: const Text('Choose a model'),
            decoration: const InputDecoration(labelText: 'Gemini model'),
            items: [
              for (final id in dropdownOptions)
                DropdownMenuItem<String>(value: id, child: Text(id)),
            ],
            onChanged: _busy ? null : _selectModel,
          ),
        if (_busy) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
        ],
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              _error!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        if (_status != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_status!),
          ),
        const SizedBox(height: 8),
        const AiUsageTile(),
      ],
    );
  }
}

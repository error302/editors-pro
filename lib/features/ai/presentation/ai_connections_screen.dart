import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/theme/studio_tokens.dart';
import '../data/ai_adapters.dart';
import '../data/ai_credentials_store.dart';
import '../domain/ai_provider.dart';
import '../providers/ai_providers.dart';

/// Manage BYOK AI providers: credentials, model discovery, real connection
/// tests and per-task model assignments.
class AiConnectionsScreen extends ConsumerWidget {
  const AiConnectionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(aiConnectionsProvider);
    final mode = ref.watch(aiExecutionModeProvider);
    final connected = state.connections.keys.toSet();
    return Scaffold(
      appBar: AppBar(title: const Text('AI Connections')),
      body: state.isLoading
          ? const Center(child: CircularProgressIndicator())
          : state.loadError != null
              ? _loadErrorState(ref, state.loadError!)
              : ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const _SectionLabel('Processing preference'),
          DropdownButton<AiExecutionMode>(
            value: mode,
            isExpanded: true,
            items: [
              for (final option in AiExecutionMode.values)
                DropdownMenuItem(value: option, child: Text(option.label)),
            ],
            onChanged: (option) {
              if (option != null) {
                ref.read(aiExecutionModeProvider.notifier).select(option);
              }
            },
          ),
          Text(
            switch (mode) {
              AiExecutionMode.auto => 'Local tools are offered first. Connected requests ask before sending.',
              AiExecutionMode.local => 'Local processing for editor suggestions.',
              AiExecutionMode.connected => 'Connected suggestions use your configured provider after you approve.',
            },
            style: const TextStyle(fontSize: 12.5, color: StudioColors.textSecondary),
          ),
          const SizedBox(height: 16),
          const Text(
            'Bring your own key. Keys stay in this device\'s secure storage '
            'and are never included in project exports.',
            style: TextStyle(fontSize: 12.5, color: StudioColors.textSecondary),
          ),
          const SizedBox(height: 16),
          if (state.list.isEmpty)
            _emptyState()
          else ...[
            const _SectionLabel('Connected providers'),
            for (final connection in state.list)
              _connectionCard(context, ref, connection,
                  isDefault: state.defaultProvider == connection.provider),
            const SizedBox(height: 8),
          ],
          const _SectionLabel('Add a provider'),
          for (final provider in AiProviderId.values)
            if (!connected.contains(provider))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.add_circle_outline, size: 20),
                title: Text(provider.label),
                subtitle: Text(provider.defaultBaseUrl.isEmpty
                    ? 'Custom endpoint'
                    : provider.defaultBaseUrl),
                onTap: () => _openProviderSheet(context, ref, provider),
              ),
          const SizedBox(height: 12),
          const _SectionLabel('Task routing'),
          const Text(
            'Only models with verified capabilities are offered for a task.',
            style: TextStyle(fontSize: 11.5, color: StudioColors.textSecondary),
          ),
          const SizedBox(height: 8),
          for (final task in AiTask.values)
            _taskRow(context, ref, task, state),
        ],
      ),
    );
  }

  Widget _emptyState() => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: StudioColors.surface,
          borderRadius: BorderRadius.circular(StudioRadius.card),
        ),
        child: const Text(
          'Connect a provider to browse compatible models. '
          'Local tools are available in the editor.',
          style: TextStyle(fontSize: 12.5),
        ),
      );

  Widget _loadErrorState(WidgetRef ref, String message) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.cloud_off_outlined,
                size: 32,
                color: StudioColors.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () =>
                    ref.read(aiConnectionsProvider.notifier).reload(),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );

  Widget _connectionCard(
    BuildContext context,
    WidgetRef ref,
    AiConnection connection, {
    required bool isDefault,
  }) {
    final selected = connection.selectedModel;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        title: Row(
          children: [
            Expanded(child: Text(connection.provider.label)),
            if (isDefault)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: StudioColors.controlSoft,
                  borderRadius: BorderRadius.circular(StudioRadius.capsule),
                ),
                child: const Text('Default',
                    style: TextStyle(
                        fontSize: 10,
                        color: StudioColors.control,
                        fontWeight: FontWeight.w600)),
              ),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(selected?.label ?? 'No model selected',
                style: const TextStyle(fontSize: 12)),
            if (selected != null && selected.capabilities.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final capability in selected.capabilities)
                      _capabilityChip(capability.label),
                  ],
                ),
              ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!isDefault)
              IconButton(
                tooltip: 'Make default',
                icon: const Icon(Icons.star_border, size: 20),
                onPressed: () =>
                    ref.read(aiConnectionsProvider.notifier).setDefault(
                          connection.provider,
                        ),
              ),
            IconButton(
              tooltip: 'Manage ${connection.provider.label}',
              icon: const Icon(Icons.tune, size: 20),
              onPressed: () =>
                  _openProviderSheet(context, ref, connection.provider),
            ),
          ],
        ),
      ),
    );
  }

  Widget _capabilityChip(String label) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: StudioColors.elevated,
          borderRadius: BorderRadius.circular(StudioRadius.capsule),
        ),
        child: Text(label,
            style: const TextStyle(
                fontSize: 9.5, color: StudioColors.textSecondary)),
      );

  Widget _taskRow(
    BuildContext context,
    WidgetRef ref,
    AiTask task,
    AiConnectionsState state,
  ) {
    final router = AiRouter(state.list);
    final candidates = router.candidates(task);
    final assigned = candidates.isNotEmpty ? candidates.first : null;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      title: Text(task.label),
      subtitle: Text(
        assigned == null
            ? 'No compatible model connected'
            : '${assigned.$2.label} · ${assigned.$1.provider.label}',
        style: TextStyle(
          fontSize: 11.5,
          color: assigned == null
              ? StudioColors.textSecondary
              : StudioColors.control,
        ),
      ),
      trailing: const Icon(Icons.chevron_right, size: 18),
      onTap: () => _openTaskSheet(context, ref, task, state),
    );
  }

  void _openTaskSheet(
    BuildContext context,
    WidgetRef ref,
    AiTask task,
    AiConnectionsState state,
  ) {
    final options = <(AiProviderId, AiModel)>[];
    for (final connection in state.list) {
      for (final model in connection.models) {
        if (task.requires.every(model.capabilities.contains)) {
          options.add((connection.provider, model));
        }
      }
    }
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('${task.label} model',
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w700)),
            ),
            if (options.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'No connected model has the required capabilities. '
                  'Connect a provider and test a capable model first.',
                  style: TextStyle(fontSize: 12.5),
                ),
              ),
            for (final (provider, model) in options)
              ListTile(
                title: Text(model.label),
                subtitle: Text(provider.label),
                trailing: state.defaultConnection?.assignedTasks[task] ==
                        model.id
                    ? const Icon(Icons.check, size: 18)
                    : null,
                onTap: () {
                  ref
                      .read(aiConnectionsProvider.notifier)
                      .assignTask(task, provider, model.id);
                  Navigator.pop(sheetContext);
                },
              ),
            ListTile(
              leading: const Icon(Icons.clear, size: 18),
              title: const Text('Clear assignment'),
              onTap: () {
                ref
                    .read(aiConnectionsProvider.notifier)
                    .assignTask(task, null, null);
                Navigator.pop(sheetContext);
              },
            ),
          ],
        ),
      ),
    );
  }

  void _openProviderSheet(
    BuildContext context,
    WidgetRef ref,
    AiProviderId provider,
  ) {
    final existing =
        ref.read(aiConnectionsProvider).connections[provider];
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: _ProviderSheet(provider: provider, existing: existing),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.label);
  final String label;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 6),
        child: Text(label,
            style: const TextStyle(
                fontSize: 13, fontWeight: FontWeight.w700)),
      );
}

/// Add/edit one provider: key, endpoint, model discovery and a real test.
class _ProviderSheet extends ConsumerStatefulWidget {
  const _ProviderSheet({required this.provider, this.existing});
  final AiProviderId provider;
  final AiConnection? existing;

  @override
  ConsumerState<_ProviderSheet> createState() => _ProviderSheetState();
}

class _ProviderSheetState extends ConsumerState<_ProviderSheet> {
  late final TextEditingController _keyController;
  late final TextEditingController _baseUrlController;
  late final TextEditingController _modelController;
  List<AiModel> _models = const [];
  AiConnectionTestResult? _result;
  bool _testing = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _keyController = TextEditingController();
    _baseUrlController = TextEditingController(
        text: existing?.baseUrl ?? widget.provider.defaultBaseUrl);
    _modelController =
        TextEditingController(text: existing?.model ?? '');
    _models = existing?.models ?? const [];
    ref.read(aiCredentialsStoreProvider).readKey(widget.provider).then((key) {
      if (mounted && key != null) _keyController.text = key;
    });
  }

  @override
  void dispose() {
    _keyController.dispose();
    _baseUrlController.dispose();
    _modelController.dispose();
    super.dispose();
  }

  AiConnection get _draft => AiConnection(
        provider: widget.provider,
        baseUrl: _baseUrlController.text.trim(),
        model: _modelController.text.trim().isEmpty
            ? null
            : _modelController.text.trim(),
        models: _models,
        assignedTasks: widget.existing?.assignedTasks ?? const {},
      );

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _result = null;
    });
    final result = await ref.read(aiConnectionTesterProvider).test(
          connection: _draft,
          apiKey: _keyController.text,
        );
    if (!mounted) return;
    setState(() {
      _testing = false;
      _result = result;
      if (result.ok && result.models.isNotEmpty) {
        _models = result.models;
        final ids = result.models.map((m) => m.id).toSet();
        if (!ids.contains(_modelController.text.trim())) {
          _modelController.text = result.models.first.id;
        }
      }
    });
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await ref
          .read(aiConnectionsProvider.notifier)
          .save(_draft, apiKey: _keyController.text);
      if (mounted) Navigator.pop(context);
    } on FormatException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _disconnect() async {
    final provider = widget.provider;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Disconnect ${provider.label}?'),
        content: const Text(
          'This deletes the saved API key from this device. '
          'You can reconnect later by adding the provider again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Disconnect and delete key'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(aiConnectionsProvider.notifier).remove(provider);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final provider = widget.provider;
    final capabilities = adapterFor(provider).supportedCapabilities;
    final result = _result;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(provider.label,
              style:
                  const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('ai-api-key'),
            controller: _keyController,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: provider.requiresKey
                  ? 'API key'
                  : 'API key (optional)',
              hintText: 'Stored in secure storage',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('ai-base-url'),
            controller: _baseUrlController,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Base URL'),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey('ai-model-${_models.length}'),
            initialValue: _models.any((m) => m.id == _modelController.text)
                ? _modelController.text
                : null,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Model'),
            hint: const Text('Test the connection to list models'),
            items: [
              for (final model in _models)
                DropdownMenuItem(
                  value: model.id,
                  child: Text(model.label, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (value) {
              if (value != null) _modelController.text = value;
            },
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _modelController,
            decoration: const InputDecoration(
              labelText: 'Model ID (manual)',
              hintText: 'provider/model-id',
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final capability in capabilities)
                Chip(
                  label: Text(capability.label,
                      style: const TextStyle(fontSize: 10.5)),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (result != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: result.ok
                    ? AppTheme.success.withValues(alpha: 0.12)
                    : AppTheme.error.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                result.message,
                style: TextStyle(
                  fontSize: 12,
                  color: result.ok ? AppTheme.success : AppTheme.error,
                ),
              ),
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _testing ? null : _test,
                icon: _testing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.wifi_tethering, size: 16),
                label: const Text('Test connection'),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(_saving ? 'Saving…' : 'Save'),
                ),
              ),
            ],
          ),
          if (widget.existing != null) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: _disconnect,
              icon: const Icon(Icons.link_off, size: 16),
              label: const Text('Disconnect and delete key'),
              style: TextButton.styleFrom(foregroundColor: AppTheme.error),
            ),
          ],
        ],
      ),
    );
  }
}

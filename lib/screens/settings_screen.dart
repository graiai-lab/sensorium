import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sensorium/services/llm/model_manager.dart';
import 'package:sensorium/services/model_download_service.dart';
import 'package:sensorium/services/settings_service.dart';
import 'package:sensorium/theme.dart';

/// Settings screen: model management and configuration.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final ModelManager _modelManager = ModelManager();
  final ModelDownloadService _downloadService = ModelDownloadService();
  final SettingsService _settingsService = SettingsService();

  List<String> _availableModelFiles = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_initModelManager());
    unawaited(_downloadService.checkAll());
    unawaited(_settingsService.load());
    _modelManager.addListener(_onUpdate);
    _downloadService.addListener(_onUpdate);
    _settingsService.addListener(_onUpdate);
  }

  Future<void> _initModelManager() async {
    await _modelManager.loadSelection();
    await _modelManager.checkModelExists();
    _availableModelFiles = await _modelManager.listAvailableModelFiles();
    if (mounted) setState(() {});
  }

  Future<void> _switchModel(String filename) async {
    final changed = await _modelManager.selectModel(filename);
    if (!changed) return;
    // Reinstall from the newly selected local file immediately.
    await _modelManager.downloadModel();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Switched to ${_modelManager.modelDisplayName}. '
            'Restart the app if a note was already generated this session.',
          ),
        ),
      );
      setState(() {});
    }
  }

  @override
  void dispose() {
    _modelManager.removeListener(_onUpdate);
    _downloadService.removeListener(_onUpdate);
    _settingsService.removeListener(_onUpdate);
    super.dispose();
  }

  void _onUpdate() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh status',
            onPressed: () {
              unawaited(_modelManager.checkModelExists());
              unawaited(_downloadService.checkAll());
            },
          ),
        ],
      ),
      body: ListView(
        children: [
          // Demo Mode
          const _SectionHeader('Demo'),
          SwitchListTile(
            title: const Text('Demo Mode'),
            subtitle: const Text('Use fixture data instead of live audio'),
            secondary: const Icon(Icons.science),
            value: _settingsService.isDemoMode,
            onChanged: (value) =>
                unawaited(_settingsService.setDemoMode(value: value)),
          ),
          const Divider(height: 32),

          // LLM Model
          const _SectionHeader('LLM Model'),
          _buildGemmaTile(),
          // Model picker (testing/demo affordance): shown when more than
          // one registry model file is present in app storage.
          if (_availableModelFiles.length > 1)
            RadioGroup<String>(
              groupValue: _modelManager.selectedModelFilename,
              onChanged: (v) {
                if (v != null) unawaited(_switchModel(v));
              },
              child: Column(
                children: [
                  for (final f in _availableModelFiles)
                    RadioListTile<String>(
                      dense: true,
                      title: Text(
                        ModelManager.knownModels[f]?.display ?? f,
                        style: const TextStyle(fontSize: 13),
                      ),
                      value: f,
                    ),
                ],
              ),
            ),

          const Divider(height: 32),

          // ASR Models
          const _SectionHeader('ASR Models'),
          for (final model in ModelDownloadService.models.where(
            (m) => ['parakeet', 'medasr', 'paraformer-en'].contains(m.id),
          ))
            _buildModelTile(model),

          const Divider(height: 32),

          // NER Models
          const _SectionHeader('NER Models'),
          for (final model in ModelDownloadService.models.where(
            (m) => m.id == 'mdm-ner',
          ))
            _buildModelTile(model),

          const SizedBox(height: 16),

          // Info
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              'All models run on-device for privacy. '
              'No data leaves your device.',
              style: Theme.of(context).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGemmaTile() {
    return ListenableBuilder(
      listenable: _modelManager,
      builder: (context, _) {
        final status = _modelManager.status;
        final progress = _modelManager.downloadProgress;
        final error = _modelManager.errorMessage;

        final (icon, color) = switch (status) {
          ModelStatus.downloaded ||
          ModelStatus.loading ||
          ModelStatus.ready => (
            Icons.check_circle,
            Theme.of(context).sensorium.success,
          ),
          ModelStatus.downloading => (
            Icons.downloading,
            Theme.of(context).colorScheme.primary,
          ),
          ModelStatus.error => (
            Icons.error,
            Theme.of(context).colorScheme.error,
          ),
          ModelStatus.notDownloaded => (
            Icons.cloud_download,
            Theme.of(context).sensorium.warning,
          ),
        };

        return ListTile(
          leading: Icon(icon, color: color),
          title: Text(_modelManager.modelDisplayName),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Clinical note generation'
                ' (${ModelManager.modelDisplaySize})',
              ),
              if (status == ModelStatus.downloading)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: LinearProgressIndicator(value: progress / 100),
                ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          ),
          trailing: switch (status) {
            ModelStatus.downloaded ||
            ModelStatus.loading ||
            ModelStatus.ready => TextButton(
              onPressed: _confirmGemmaUninstall,
              child: const Text('Remove'),
            ),
            ModelStatus.downloading => Text('$progress%'),
            ModelStatus.error => IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: _modelManager.downloadModel,
            ),
            ModelStatus.notDownloaded => FilledButton.tonal(
              onPressed: _modelManager.downloadModel,
              child: const Text('Install'),
            ),
          },
        );
      },
    );
  }

  void _confirmGemmaUninstall() {
    unawaited(
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Remove Gemma 3n E4B?'),
          content: const Text('You can reinstall it later.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(_modelManager.deleteModel());
              },
              child: const Text('Remove'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModelTile(ModelInfo model) {
    final status = _downloadService.statusOf(model.id);
    final progress = _downloadService.progressOf(model.id);
    final error = _downloadService.errorOf(model.id);

    final (icon, color) = switch (status) {
      DownloadStatus.installed => (
        Icons.check_circle,
        Theme.of(context).sensorium.success,
      ),
      DownloadStatus.downloading => (
        Icons.downloading,
        Theme.of(context).colorScheme.primary,
      ),
      DownloadStatus.error => (
        Icons.error,
        Theme.of(context).colorScheme.error,
      ),
      DownloadStatus.notInstalled => (
        Icons.cloud_download,
        Theme.of(context).sensorium.warning,
      ),
    };

    return ListTile(
      leading: Icon(icon, color: color),
      title: Text(model.displayName),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(model.description),
          if (status == DownloadStatus.downloading)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LinearProgressIndicator(value: progress / 100),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                error,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ),
        ],
      ),
      trailing: switch (status) {
        DownloadStatus.installed => TextButton(
          onPressed: () => _confirmUninstall(model),
          child: const Text('Remove'),
        ),
        DownloadStatus.downloading => Text('$progress%'),
        DownloadStatus.error => IconButton(
          icon: const Icon(Icons.refresh),
          onPressed: () => _downloadService.install(model.id),
        ),
        DownloadStatus.notInstalled => FilledButton.tonal(
          onPressed: () => _downloadService.install(model.id),
          child: const Text('Install'),
        ),
      },
    );
  }

  void _confirmUninstall(ModelInfo model) {
    unawaited(
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Remove ${model.displayName}?'),
          content: const Text('You can reinstall it later.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(_downloadService.uninstall(model.id));
              },
              child: const Text('Remove'),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
      ),
    );
  }
}

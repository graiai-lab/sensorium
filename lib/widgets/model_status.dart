import 'package:flutter/material.dart';
import 'package:sensorium/services/llm/model_manager.dart';

class ModelStatusWidget extends StatelessWidget {
  final ModelManager modelManager;
  final VoidCallback onDownload;
  final VoidCallback onLoad;

  const ModelStatusWidget({
    super.key,
    required this.modelManager,
    required this.onDownload,
    required this.onLoad,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: modelManager,
      builder: (context, _) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          color: _backgroundColor(context),
          child: Row(
            children: [
              Icon(_icon, size: 20, color: _iconColor(context)),
              const SizedBox(width: 8),
              Expanded(child: _buildContent(context)),
              _buildAction(context),
            ],
          ),
        );
      },
    );
  }

  Color _backgroundColor(BuildContext context) {
    switch (modelManager.status) {
      case ModelStatus.ready:
        return Colors.green.shade50;
      case ModelStatus.error:
        return Colors.red.shade50;
      case ModelStatus.downloading:
      case ModelStatus.loading:
        return Colors.blue.shade50;
      case ModelStatus.notDownloaded:
      case ModelStatus.downloaded:
        return Colors.orange.shade50;
    }
  }

  IconData get _icon {
    switch (modelManager.status) {
      case ModelStatus.ready:
        return Icons.check_circle;
      case ModelStatus.error:
        return Icons.error;
      case ModelStatus.downloading:
      case ModelStatus.loading:
        return Icons.hourglass_top;
      case ModelStatus.downloaded:
        return Icons.download_done;
      case ModelStatus.notDownloaded:
        return Icons.cloud_download;
    }
  }

  Color _iconColor(BuildContext context) {
    switch (modelManager.status) {
      case ModelStatus.ready:
        return Colors.green;
      case ModelStatus.error:
        return Colors.red;
      case ModelStatus.downloading:
      case ModelStatus.loading:
        return Colors.blue;
      case ModelStatus.notDownloaded:
      case ModelStatus.downloaded:
        return Colors.orange;
    }
  }

  Widget _buildContent(BuildContext context) {
    switch (modelManager.status) {
      case ModelStatus.notDownloaded:
        return const Text('Model not downloaded (Gemma 3n E4B, ~6.5GB)');
      case ModelStatus.downloading:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Downloading... ${modelManager.downloadProgress}%'),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: modelManager.downloadProgress / 100),
          ],
        );
      case ModelStatus.downloaded:
        return const Text('Model downloaded. Tap Load to start.');
      case ModelStatus.loading:
        return const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 16, height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 8),
            Text('Loading model...'),
          ],
        );
      case ModelStatus.ready:
        return const Text('Model ready');
      case ModelStatus.error:
        return Text(
          modelManager.errorMessage ?? 'Unknown error',
          style: const TextStyle(color: Colors.red),
        );
    }
  }

  Widget _buildAction(BuildContext context) {
    switch (modelManager.status) {
      case ModelStatus.notDownloaded:
      case ModelStatus.error:
        return TextButton(onPressed: onDownload, child: const Text('Download'));
      case ModelStatus.downloaded:
        return TextButton(onPressed: onLoad, child: const Text('Load'));
      case ModelStatus.downloading:
      case ModelStatus.loading:
        return const SizedBox.shrink();
      case ModelStatus.ready:
        return const Icon(Icons.check, color: Colors.green, size: 20);
    }
  }
}

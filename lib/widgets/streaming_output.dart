import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class StreamingOutput extends StatelessWidget {
  final String text;
  final bool isGenerating;
  final VoidCallback? onCopy;

  const StreamingOutput({
    super.key,
    required this.text,
    this.isGenerating = false,
    this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    if (text.isEmpty && !isGenerating) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              isGenerating ? 'Generating...' : 'Output',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            if (text.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.copy, size: 18),
                tooltip: 'Copy to clipboard',
                onPressed: () {
                  unawaited(Clipboard.setData(ClipboardData(text: text)));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Copied to clipboard'),
                      duration: Duration(seconds: 1),
                    ),
                  );
                  onCopy?.call();
                },
              ),
          ],
        ),
        const SizedBox(height: 4),
        Container(
          constraints: const BoxConstraints(minHeight: 100),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.grey.shade50,
            border: Border.all(color: Colors.grey.shade300),
            borderRadius: BorderRadius.circular(8),
          ),
          child: SelectableText(
            text.isEmpty ? ' ' : text,
            style: const TextStyle(fontSize: 14, height: 1.5),
          ),
        ),
        if (isGenerating)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: LinearProgressIndicator(),
          ),
      ],
    );
  }
}

import 'package:flutter/material.dart';

/// Displays the live transcript from ASR processing.
class TranscriptPanel extends StatelessWidget {
  final String transcript;
  final bool isRecording;

  const TranscriptPanel({
    super.key,
    required this.transcript,
    this.isRecording = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text('Transcript', style: Theme.of(context).textTheme.titleSmall),
            if (isRecording) ...[
              const SizedBox(width: 8),
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: Colors.red,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                'Recording',
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: Colors.red),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        Expanded(
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.grey.shade50,
              border: Border.all(color: Colors.grey.shade300),
              borderRadius: BorderRadius.circular(8),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                transcript.isEmpty
                    ? 'Transcript will appear here...'
                    : transcript,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: transcript.isEmpty
                      ? Colors.grey.shade400
                      : Colors.black87,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

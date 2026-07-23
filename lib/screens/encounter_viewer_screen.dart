import 'package:flutter/material.dart';
import 'package:sensorium/models/mdm_result.dart';
import 'package:sensorium/widgets/mdm_panel.dart';

/// Read-only viewer for a saved conversation/dictation encounter.
///
/// Recent Encounters rows open here (sim rows reopen EncounterScreen so the
/// debrief can be regenerated). Pure display — no services, no editing; the
/// saved bundle is shown exactly as persisted.
class EncounterViewerScreen extends StatelessWidget {
  const EncounterViewerScreen({
    super.key,
    required this.title,
    required this.note,
    required this.transcript,
    this.mdmResult,
    this.startTime,
  });

  final String title;
  final String note;
  final String transcript;
  final MdmResult? mdmResult;
  final DateTime? startTime;

  @override
  Widget build(BuildContext context) {
    final subtitle = startTime == null
        ? null
        : '${startTime!.year}-'
              '${startTime!.month.toString().padLeft(2, '0')}-'
              '${startTime!.day.toString().padLeft(2, '0')} '
              '${startTime!.hour.toString().padLeft(2, '0')}:'
              '${startTime!.minute.toString().padLeft(2, '0')}';
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title),
              if (subtitle != null)
                Text(
                  subtitle,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          ),
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Note'),
              Tab(text: 'Transcript'),
              Tab(text: 'MDM'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _TextTab(
              text: note,
              emptyMessage: 'No note was generated for this encounter.',
            ),
            _TextTab(
              text: transcript,
              emptyMessage: 'No transcript was saved for this encounter.',
            ),
            // MdmPanel's null state says "Tap Analyze MDM" — wrong hint in a
            // read-only viewer, so handle the no-analysis case here.
            if (mdmResult == null)
              const _TextTab(
                text: '',
                emptyMessage: 'No MDM analysis was saved for this encounter.',
              )
            else
              MdmPanel(result: mdmResult),
          ],
        ),
      ),
    );
  }
}

class _TextTab extends StatelessWidget {
  const _TextTab({required this.text, required this.emptyMessage});

  final String text;
  final String emptyMessage;

  @override
  Widget build(BuildContext context) {
    if (text.trim().isEmpty) {
      return Center(
        child: Text(
          emptyMessage,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: SelectableText(
        text,
        style: Theme.of(context).textTheme.bodyMedium,
      ),
    );
  }
}

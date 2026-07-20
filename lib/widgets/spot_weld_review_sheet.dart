import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sensorium/services/note_editing/diff.dart';
import 'package:sensorium/services/note_editing/spot_weld_scanner.dart';
import 'package:sensorium/services/note_editing/spot_weld_service.dart';
import 'package:sensorium/theme.dart';

/// Diff-and-accept review for a spot-weld edit (SPEC Stage 7).
///
/// UX (decided 2026-07-06): scanner findings sit in a CLICKABLE TOP-LIST —
/// tapping one scrolls to and highlights the affected hunk. Every hunk
/// shows BEFORE/AFTER with an accept/reject toggle (default: accepted).
/// "Apply" pops the sheet with the reconstructed note (accepted hunks
/// applied, rejected reverted); "Discard" pops null.
class SpotWeldReviewSheet extends StatefulWidget {
  /// Creates the sheet for one edit result.
  const SpotWeldReviewSheet({required this.result, super.key});

  /// The spot-weld output under review.
  final SpotWeldEditResult result;

  @override
  State<SpotWeldReviewSheet> createState() => _SpotWeldReviewSheetState();
}

class _SpotWeldReviewSheetState extends State<SpotWeldReviewSheet> {
  late final Set<int> _accepted = {
    for (var i = 0; i < widget.result.hunks.length; i++) i,
  };
  late final List<GlobalKey> _hunkKeys = [
    for (var i = 0; i < widget.result.hunks.length; i++) GlobalKey(),
  ];
  int? _highlightedHunk;

  /// Best-effort finding→hunk mapping: the first hunk whose changed lines
  /// contain the finding's evidence text (case-insensitive). Findings that
  /// don't map (e.g. dropped content that appears in NO hunk) stay
  /// unlinked and render without a chevron.
  int? _hunkForFinding(ScannerFinding finding) {
    final needle = finding.evidence.toLowerCase().trim();
    if (needle.isEmpty) return null;
    for (var i = 0; i < widget.result.hunks.length; i++) {
      final hunk = widget.result.hunks[i];
      final haystack = [
        ...hunk.editedLines,
        ...hunk.priorLines,
      ].join('\n').toLowerCase();
      if (haystack.contains(needle)) return i;
    }
    return null;
  }

  void _scrollToHunk(int index) {
    setState(() => _highlightedHunk = index);
    final ctx = _hunkKeys[index].currentContext;
    if (ctx != null) {
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 300),
          alignment: 0.1,
        ),
      );
    }
  }

  Color _severityColor(BuildContext context, String severity) =>
      switch (severity) {
        'warning' => Theme.of(context).sensorium.warning,
        'info' => Theme.of(context).colorScheme.primary,
        _ => Theme.of(context).colorScheme.error,
      };

  @override
  Widget build(BuildContext context) {
    final result = widget.result;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Review edits (${result.hunks.length} changes)',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView(
                children: [
                  // Clickable findings top-list.
                  for (final finding in result.findings)
                    _FindingTile(
                      finding: finding,
                      color: _severityColor(context, finding.severity),
                      linkedHunk: _hunkForFinding(finding),
                      onTap: _scrollToHunk,
                    ),
                  if (result.findings.isNotEmpty) const Divider(),
                  for (var i = 0; i < result.hunks.length; i++)
                    _HunkCard(
                      key: _hunkKeys[i],
                      hunk: result.hunks[i],
                      accepted: _accepted.contains(i),
                      highlighted: _highlightedHunk == i,
                      onChanged: (accept) => setState(() {
                        if (accept) {
                          _accepted.add(i);
                        } else {
                          _accepted.remove(i);
                        }
                      }),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Discard'),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(
                    applyAcceptedHunks(
                      result.priorNote,
                      result.hunks,
                      _accepted,
                    ),
                  ),
                  child: Text('Apply ${_accepted.length} accepted'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _FindingTile extends StatelessWidget {
  const _FindingTile({
    required this.finding,
    required this.color,
    required this.linkedHunk,
    required this.onTap,
  });

  final ScannerFinding finding;
  final Color color;
  final int? linkedHunk;
  final void Function(int hunkIndex) onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      leading: Icon(Icons.warning_amber, color: color, size: 20),
      title: Text(finding.message),
      subtitle: Text(finding.type),
      trailing: linkedHunk != null ? const Icon(Icons.chevron_right) : null,
      onTap: linkedHunk != null ? () => onTap(linkedHunk!) : null,
    );
  }
}

class _HunkCard extends StatelessWidget {
  const _HunkCard({
    required this.hunk,
    required this.accepted,
    required this.highlighted,
    required this.onChanged,
    super.key,
  });

  final DiffHunk hunk;
  final bool accepted;
  final bool highlighted;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Card(
      shape: highlighted
          ? RoundedRectangleBorder(
              side: BorderSide(
                color: Theme.of(context).sensorium.warning,
                width: 2,
              ),
              borderRadius: BorderRadius.circular(12),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hunk.priorLines.isNotEmpty)
              Container(
                width: double.infinity,
                color: Theme.of(context)
                    .colorScheme
                    .error
                    .withValues(alpha: 0.12),
                padding: const EdgeInsets.all(6),
                child: Text(
                  hunk.priorLines.join('\n'),
                  style: const TextStyle(
                    decoration: TextDecoration.lineThrough,
                  ),
                ),
              ),
            if (hunk.editedLines.isNotEmpty)
              Container(
                width: double.infinity,
                color: Theme.of(context)
                    .sensorium
                    .success
                    .withValues(alpha: 0.12),
                padding: const EdgeInsets.all(6),
                child: Text(hunk.editedLines.join('\n')),
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                const Text('Accept'),
                Switch(value: accepted, onChanged: onChanged),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

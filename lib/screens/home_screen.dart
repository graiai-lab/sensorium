import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/models/note_type.dart';
import 'package:sensorium/screens/encounter_screen.dart';
import 'package:sensorium/screens/encounter_viewer_screen.dart';
import 'package:sensorium/services/debug/capture_export_service.dart';
import 'package:sensorium/services/note/note_service.dart';
import 'package:sensorium/services/settings_service.dart';
import 'package:sensorium/theme.dart';

/// Width (logical pixels) from which the four mode cards sit in one row.
/// Material's compact window class ends at 600.
const double _wideCardsMinWidth = 600;

/// Home screen: encounter list and new encounter button.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final NoteService _noteService = NoteService();
  final SettingsService _settingsService = SettingsService();
  final CaptureExportService _captureExport = CaptureExportService();
  List<Map<String, dynamic>> _encounters = [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadEncounters());
    unawaited(_settingsService.load());
    _settingsService.addListener(_onSettingsUpdate);
  }

  @override
  void dispose() {
    _settingsService.removeListener(_onSettingsUpdate);
    super.dispose();
  }

  void _onSettingsUpdate() {
    if (mounted) setState(() {});
  }

  /// Open a saved conversation/dictation encounter in the read-only viewer
  /// (note + transcript + saved MDM analysis).
  Future<void> _openEncounterViewer(String id, String title) async {
    final bundle = await _noteService.loadEncounterBundle(id);
    if (!mounted) return;
    if (bundle == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('That encounter has no saved content.')),
      );
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => EncounterViewerScreen(
          title: title,
          note: bundle.note,
          transcript: bundle.transcript,
          mdmResult: bundle.mdmResult,
          startTime: bundle.startTime,
        ),
      ),
    );
  }

  /// Reopen a saved Code/Sim encounter with its transcript restored, so the
  /// debrief can be viewed or (re)generated with the Feedback button without
  /// re-running the ~9-minute transcription.
  Future<void> _openSimEncounter(String id) async {
    final loaded = await _noteService.loadSimEncounter(id);
    if (!mounted) return;
    if (loaded == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('That sim has no saved transcript.')),
      );
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => EncounterScreen(
          mode: EncounterMode.sim,
          isDemo: _settingsService.isDemoMode,
          initialSimTranscript: loaded.transcript,
          initialSimFeedback: loaded.feedback,
        ),
      ),
    );
    await _loadEncounters();
  }

  /// Reopen an encounter whose note generation was killed mid-way, with its
  /// transcript verbatim, and let the note resume from its journal.
  Future<void> _resumeInterruptedNote(Map<String, dynamic> e) async {
    final bundle = await _noteService.loadEncounterBundle(e['id'] as String);
    if (!mounted) return;
    final transcript = bundle?.transcript;
    if (transcript == null || transcript.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('That encounter has no transcript.')),
      );
      return;
    }
    final typeName = e['interruptedNoteType'] as String?;
    // An interrupted note resumes as the type it was being generated as,
    // or not at all: falling back to follow-up would finish another type's
    // note as a follow-up note.
    final type = NoteType.values.where((t) => t.name == typeName).firstOrNull;
    if (type == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Cannot resume: unknown note type "${typeName ?? ''}".',
          ),
        ),
      );
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => EncounterScreen(
          mode: EncounterMode.conversation,
          isDemo: _settingsService.isDemoMode,
          initialTranscript: transcript,
          resumeNoteType: type,
        ),
      ),
    );
    await _loadEncounters();
  }

  /// Dev: copy the on-disk pipeline capture sidecars to the app's external
  /// files dir so they can be pulled off a release build via adb (release
  /// builds block `run-as`, and captures live in app-private storage).
  Future<void> _exportCaptures() async {
    try {
      final result = await _captureExport.exportCaptures();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Exported ${result.captureCount} capture(s) + '
            '${result.encounterCount} saved sim(s) to ${result.destDir}',
          ),
          duration: const Duration(seconds: 6),
        ),
      );
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export failed: $e')),
      );
    }
  }

  Future<void> _loadEncounters() async {
    final encounters = await _noteService.listEncounters();
    setState(() => _encounters = encounters);
  }

  /// Update Note flow: pick a saved encounter with a note, open a
  /// dictation encounter seeded with that note (spot-weld edits happen
  /// from within the encounter screen).
  Future<void> _startNoteUpdate() async {
    final withNotes = _encounters.where((e) => e['hasNote'] == true).toList();
    if (withNotes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No saved notes yet — create one first.'),
        ),
      );
      return;
    }
    final picked = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Update which note?',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            for (final e in withNotes)
              ListTile(
                leading: const Icon(Icons.description),
                title: Text((e['startTime'] as String?) ?? ''),
                subtitle: Text('${e['mode']}'),
                onTap: () => Navigator.of(sheetContext).pop(e),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final note = await _noteService.loadEncounterNote(
      picked['id'] as String,
    );
    if (note == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not load that note.')),
        );
      }
      return;
    }
    if (!mounted) return;
    unawaited(
      Navigator.of(context)
          .push<void>(
            MaterialPageRoute<void>(
              builder: (_) => EncounterScreen(
                mode: EncounterMode.dictation,
                isDemo: _settingsService.isDemoMode,
                initialNote: note,
              ),
            ),
          )
          .then((_) => _loadEncounters()),
    );
  }

  void _startNewEncounter(EncounterMode mode) {
    unawaited(
      Navigator.of(context)
          .push<void>(
            MaterialPageRoute<void>(
              builder: (_) => EncounterScreen(
                mode: mode,
                isDemo: _settingsService.isDemoMode,
                initialNoteType: _settingsService.lastNoteType,
                onNoteTypeChanged: (t) =>
                    unawaited(_settingsService.setLastNoteType(t)),
              ),
            ),
          )
          .then((_) => _loadEncounters()),
    );
  }

  /// The four new-encounter cards: a 2x2 grid when narrow, one row of four
  /// when the screen is wide enough (landscape), so the encounter list
  /// stays in view.
  Widget _modeCards() {
    final cards = <Widget>[
      _NewEncounterCard(
        icon: Icons.people,
        title: 'Conversation',
        subtitle: 'Record doctor-patient conversation',
        onTap: () => _startNewEncounter(EncounterMode.conversation),
      ),
      _NewEncounterCard(
        icon: Icons.mic,
        title: 'Dictation',
        subtitle: 'Dictate notes directly',
        onTap: () => _startNewEncounter(EncounterMode.dictation),
      ),
      _NewEncounterCard(
        icon: Icons.edit_note,
        title: 'Update Note',
        subtitle: 'Dictate changes to an existing note',
        onTap: _startNoteUpdate,
      ),
      _NewEncounterCard(
        icon: Icons.monitor_heart,
        title: 'Code/Sim',
        subtitle: 'Record a sim, get debrief feedback',
        onTap: () => _startNewEncounter(EncounterMode.sim),
      ),
    ];
    Widget row(List<Widget> items) => IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 12),
            Expanded(child: items[i]),
          ],
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= _wideCardsMinWidth) return row(cards);
        return Column(
          children: [
            row(cards.sublist(0, 2)),
            const SizedBox(height: 12),
            row(cards.sublist(2)),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sensorium'),
        actions: [
          if (_settingsService.isDemoMode)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Chip(
                label: Text(
                  'DEMO',
                  style: TextStyle(
                    color: Theme.of(context).sensorium.onWarningContainer,
                  ),
                ),
                backgroundColor: Theme.of(context).sensorium.warningContainer,
                side: BorderSide(color: Theme.of(context).sensorium.warning),
                visualDensity: VisualDensity.compact,
              ),
            ),
          IconButton(
            tooltip: 'Export debug captures (dev)',
            icon: const Icon(Icons.download_for_offline),
            onPressed: () => unawaited(_exportCaptures()),
          ),
          IconButton(
            tooltip: 'Gemma ASR test (dev)',
            icon: const Icon(Icons.mic_external_on),
            onPressed: () async {
              await Navigator.of(context).pushNamed('/gemma-asr-test');
            },
          ),
          IconButton(
            tooltip: 'Generation benchmark (dev)',
            icon: const Icon(Icons.timer),
            onPressed: () async {
              await Navigator.of(context).pushNamed('/gen-bench');
            },
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: () async {
              await Navigator.of(context).pushNamed('/settings');
              await _settingsService.load();
            },
          ),
        ],
      ),
      // One scroll view for the whole body: in landscape the four mode
      // cards alone are taller than the screen, so a fixed Column
      // overflowed.
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: SliverToBoxAdapter(child: _modeCards()),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Recent Encounters',
                      style: Theme.of(context).textTheme.titleMedium,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    '${_encounters.length} total',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ),
          const SliverToBoxAdapter(child: Divider()),
          if (_encounters.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Text('No encounters yet. Start a new one above.'),
              ),
            )
          else
            SliverList.builder(
              itemCount: _encounters.length,
              itemBuilder: (context, index) {
                final encounter = _encounters[index];
                final mode = encounter['mode'] as String?;
                final (modeIcon, modeTitle) = switch (mode) {
                  'conversation' => (Icons.people, 'Conversation'),
                  'sim' => (Icons.monitor_heart, 'Code/Sim'),
                  _ => (Icons.mic, 'Dictation'),
                };
                final interrupted = encounter['noteInterrupted'] == true;
                return ListTile(
                  leading: Icon(
                    interrupted ? Icons.restart_alt : modeIcon,
                  ),
                  title: Text(modeTitle),
                  subtitle: Text(
                    interrupted
                        ? 'Note interrupted. Tap to resume.'
                        : (encounter['startTime'] as String?) ?? '',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => unawaited(
                    interrupted
                        ? _resumeInterruptedNote(encounter)
                        : mode == 'sim'
                        ? _openSimEncounter(encounter['id'] as String)
                        : _openEncounterViewer(
                            encounter['id'] as String,
                            modeTitle,
                          ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

class _NewEncounterCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _NewEncounterCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(
                  icon,
                  size: 36,
                  color: Theme.of(context).colorScheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

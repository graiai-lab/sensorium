import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sensorium/models/encounter.dart';
import 'package:sensorium/screens/encounter_screen.dart';
import 'package:sensorium/screens/pipeline_test_screen.dart';
import 'package:sensorium/services/note/note_service.dart';

/// Home screen: encounter list and new encounter button.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final NoteService _noteService = NoteService();
  List<Map<String, dynamic>> _encounters = [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadEncounters());
  }

  Future<void> _loadEncounters() async {
    final encounters = await _noteService.listEncounters();
    setState(() => _encounters = encounters);
  }

  void _startNewEncounter(EncounterMode mode) {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => EncounterScreen(mode: mode),
        ),
      ).then((_) => _loadEncounters()),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sensorium'),
        actions: [
          IconButton(
            icon: const Icon(Icons.science),
            tooltip: 'Pipeline Test',
            onPressed: () {
              unawaited(
                Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => const PipelineTestScreen(),
                  ),
                ),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: () {
              unawaited(Navigator.of(context).pushNamed('/settings'));
            },
          ),
        ],
      ),
      body: Column(
        children: [
          // New encounter buttons
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: _NewEncounterCard(
                    icon: Icons.people,
                    title: 'Conversation',
                    subtitle: 'Record doctor-patient conversation',
                    onTap: () => _startNewEncounter(EncounterMode.conversation),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: _NewEncounterCard(
                    icon: Icons.mic,
                    title: 'Dictation',
                    subtitle: 'Dictate notes directly',
                    onTap: () => _startNewEncounter(EncounterMode.dictation),
                  ),
                ),
              ],
            ),
          ),

          // Encounter history
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Text(
                  'Recent Encounters',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const Spacer(),
                Text(
                  '${_encounters.length} total',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          const Divider(),

          Expanded(
            child: _encounters.isEmpty
                ? const Center(
                    child: Text('No encounters yet. Start a new one above.'),
                  )
                : ListView.builder(
                    itemCount: _encounters.length,
                    itemBuilder: (context, index) {
                      final encounter = _encounters[index];
                      return ListTile(
                        leading: Icon(
                          encounter['mode'] == 'conversation'
                              ? Icons.people
                              : Icons.mic,
                        ),
                        title: Text(
                          encounter['mode'] == 'conversation'
                              ? 'Conversation'
                              : 'Dictation',
                        ),
                        subtitle: Text(
                          (encounter['startTime'] as String?) ?? '',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                      );
                    },
                  ),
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
              Icon(icon, size: 48, color: Theme.of(context).primaryColor),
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

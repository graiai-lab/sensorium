import 'package:flutter/material.dart';
import 'package:sensorium/models/clinical_entity.dart';

/// Displays extracted clinical entities grouped by type.
class EntityPanel extends StatelessWidget {
  final List<ClinicalEntity> entities;
  final bool isProcessing;

  const EntityPanel({
    super.key,
    required this.entities,
    this.isProcessing = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text('Entities', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(width: 8),
            Text(
              '(${entities.length})',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (isProcessing) ...[
              const SizedBox(width: 8),
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        if (entities.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              'No entities extracted yet',
              style: TextStyle(color: Colors.grey.shade400),
              textAlign: TextAlign.center,
            ),
          )
        else
          ..._buildGroupedEntities(context),
      ],
    );
  }

  List<Widget> _buildGroupedEntities(BuildContext context) {
    final grouped = <ClinicalEntityType, List<ClinicalEntity>>{};
    for (final entity in entities) {
      grouped.putIfAbsent(entity.type, () => []).add(entity);
    }

    final widgets = <Widget>[];
    for (final entry in grouped.entries) {
      widgets.add(Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 4),
        child: Text(
          entry.value.first.typeLabel,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.bold,
            color: _typeColor(entry.key),
          ),
        ),
      ));

      for (final entity in entry.value) {
        widgets.add(Container(
          margin: const EdgeInsets.only(bottom: 4),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: _typeColor(entity.type).withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: _typeColor(entity.type).withValues(alpha: 0.3),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  entity.text,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              if (entity.assertion != null)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade200,
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: Text(
                    entity.assertion!,
                    style: const TextStyle(fontSize: 10),
                  ),
                ),
            ],
          ),
        ));
      }
    }

    return widgets;
  }

  Color _typeColor(ClinicalEntityType type) {
    switch (type) {
      case ClinicalEntityType.symptom:
        return Colors.red;
      case ClinicalEntityType.medication:
        return Colors.blue;
      case ClinicalEntityType.condition:
        return Colors.purple;
      case ClinicalEntityType.finding:
        return Colors.teal;
      case ClinicalEntityType.allergy:
        return Colors.orange;
      case ClinicalEntityType.familyHistory:
        return Colors.brown;
      case ClinicalEntityType.procedure:
        return Colors.indigo;
      case ClinicalEntityType.test:
        return Colors.cyan;
      case ClinicalEntityType.planItem:
        return Colors.green;
      case ClinicalEntityType.socialHistory:
        return Colors.lime;
      case ClinicalEntityType.unknown:
        return Colors.grey;
    }
  }
}

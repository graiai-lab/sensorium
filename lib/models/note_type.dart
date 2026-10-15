/// Clinical note types supported by the generation pipeline.
///
/// Lives in models/ rather than beside the generation service because BOTH
/// the service and `ClinicalPrompts` need it: the single-pass path picks a
/// prompt by type, and the map-reduce path must carry the type through chunk
/// and merge so a long transcript keeps its note-type shape.
enum NoteType {
  outpatientFollowup,
  outpatientInitial,
  erInitial,
  admissionHp,
  inpatientSoap,
  consultSpecialty,
}

/// The note type a dev screen or on-device test was built for:
/// `--dart-define=NOTE_TYPE=<name>`. There is no default; a default of
/// follow-up ran every bench and test as a follow-up note without saying
/// so (audit 2026-10-15).
NoteType noteTypeFromDefine(String value) {
  for (final t in NoteType.values) {
    if (t.name == value) return t;
  }
  throw StateError(
    'build with --dart-define=NOTE_TYPE=<one of '
    '${NoteType.values.map((t) => t.name).join(", ")}>; got "$value"',
  );
}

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

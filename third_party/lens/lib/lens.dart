/// On-device clinical NER using BioClinical-ModernBERT + CRF via ONNX Runtime.
///
/// Usage:
/// ```dart
/// final extractor = await LensEntityExtractor.create(
///   modelPath: 'path/to/model.onnx',
///   tokenizerPath: 'path/to/tokenizer.json',
/// );
/// final entities = extractor.extract('Patient presents with pneumonia...');
/// extractor.dispose();
/// ```
library;

export 'src/bio_decoder.dart' show AnnotatedEntity, BioDecoder;
export 'src/entity_extractor.dart';
export 'src/note_text.dart';
export 'src/ort_bridge.dart' show OrtBridge, OrtException;
export 'src/tokenizer.dart' show BpeTokenizer, TokenizedOutput;

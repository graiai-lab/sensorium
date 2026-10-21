import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:sensorium/services/note/note_markdown.dart';

/// Editable clinical note widget.
///
/// The note is shown formatted (headings, bullets, bold) in a flutter_quill
/// editor, so a reader never sees markdown asterisks (Grey, 2026-10-21).
/// Markdown stays the stored form: [initialText] is markdown and
/// [onChanged] is called with markdown (note_markdown.dart, proved
/// byte-identical on 360 generated notes).
class NoteEditor extends StatefulWidget {
  final String initialText;
  final bool isGenerating;
  final ValueChanged<String> onChanged;
  final ValueChanged<bool>? onFocusChanged;
  final VoidCallback? onUndo;
  final bool canUndo;

  /// When true, the editor lays out at its content height (for embedding
  /// in a scrolling page — the whole note is visible and the OUTER
  /// scrollable scrolls it). When false (default), the editor fills its
  /// bounded parent and the text scrolls internally (dictation layout).
  ///
  /// The fixed-height + internal-scroll combination inside a page that
  /// also scrolls was a nested-scroll trap: drags outside the box moved
  /// the page, and the rest of the note felt unreachable (2026-07-20
  /// demo-filming feedback).
  final bool shrinkWrap;

  const NoteEditor({
    super.key,
    required this.initialText,
    this.isGenerating = false,
    required this.onChanged,
    this.onFocusChanged,
    this.onUndo,
    this.canUndo = false,
    this.shrinkWrap = false,
  });

  @override
  State<NoteEditor> createState() => NoteEditorState();
}

class NoteEditorState extends State<NoteEditor> {
  late QuillController _controller;
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();
  bool _userEditing = false;

  /// The markdown last loaded from the parent or reported to it. A change
  /// that leaves the markdown equal to this (a selection move) is not an
  /// edit.
  String _markdown = '';

  /// Edits made by this widget itself that must not reach `onChanged`
  /// (loading the parent's text, tentative preview text).
  bool _silent = false;

  // Range occupied by tentative (preview) text, in document offsets, or
  // null when no preview is present. Half-open [start, end).
  int? _tentativeStart;
  int? _tentativeEnd;

  bool get _hasTentative => _tentativeStart != null && _tentativeEnd != null;

  /// Whether the user is currently focused on the editor (actively editing).
  bool get isUserEditing => _userEditing;

  /// The editor's document, for tests.
  @visibleForTesting
  QuillController get controller => _controller;

  /// The tentative preview range in document offsets, for tests.
  @visibleForTesting
  TextRange? get tentativeRange => _hasTentative
      ? TextRange(start: _tentativeStart!, end: _tentativeEnd!)
      : null;

  /// The note as markdown, tentative preview text excluded.
  String get markdown => _markdown;

  int get _end => _controller.document.length - 1;

  int get _cursor {
    final s = _controller.selection;
    return s.isValid && s.start >= 0 && s.start <= _end ? s.start : _end;
  }

  /// Insert text at the current cursor position (or replace
  /// the current selection). If no cursor is active, appends.
  void insertAtCursor(String text) {
    final s = _controller.selection;
    final valid = s.isValid && s.start >= 0 && s.end <= _end;
    final at = valid ? s.start : _end;
    _insertPlain(at, valid ? s.end - s.start : 0, text);
  }

  /// Insert [text] as plain text: it must not take on the bold of a
  /// label it follows, nor the tentative underline it replaces.
  void _insertPlain(int at, int len, String text) {
    _controller.replaceText(
      at,
      len,
      text,
      TextSelection.collapsed(offset: at + text.length),
    );
    for (final a in [Attribute.bold, Attribute.italic, Attribute.underline]) {
      _controller.formatText(at, text.length, Attribute.clone(a, null));
    }
  }

  /// Place tentative (preview) text at the current cursor position.
  /// Rendered underlined to signal it's not yet committed. Subsequent
  /// calls replace the previous tentative text.
  /// No-op while the user is focused on the editor.
  /// Does NOT fire onChanged — tentative is not note content.
  void setTentative(String text) {
    if (_userEditing) return;
    _silently(() {
      final at = _stripTentative();
      _insertPlain(at, 0, text);
      _controller.formatText(at, text.length, Attribute.underline);
      _tentativeStart = at;
      _tentativeEnd = at + text.length;
    });
  }

  /// Replace the current tentative range (if any) with finalized [text].
  /// Fires onChanged. If no tentative is active, inserts [text] at the
  /// current cursor (fallback to insert).
  void commitTentative(String text) {
    late int at;
    _silently(() => at = _stripTentative());
    _insertPlain(at, 0, text);
  }

  /// Remove any tentative text from the editor.
  /// Does not fire onChanged (tentative was never committed content).
  void clearTentative() {
    if (!_hasTentative) return;
    _silently(() {
      final at = _stripTentative();
      _controller.updateSelection(
        TextSelection.collapsed(offset: at),
        ChangeSource.local,
      );
    });
  }

  /// Delete the tentative text if there is any; returns where it was, or
  /// the cursor when there was none.
  int _stripTentative() {
    final start = _tentativeStart;
    final end = _tentativeEnd;
    _tentativeStart = null;
    _tentativeEnd = null;
    if (start != null && end != null && start <= end && end <= _end) {
      _controller.replaceText(
        start,
        end - start,
        '',
        TextSelection.collapsed(offset: start),
      );
      return start;
    }
    return _cursor;
  }

  void _silently(VoidCallback edit) {
    _silent = true;
    try {
      edit();
    } finally {
      _silent = false;
    }
  }

  void _load(String markdown) {
    _silently(() {
      _controller.document = Document.fromDelta(markdownToDelta(markdown));
      _markdown = markdown;
    });
  }

  void _onControllerChanged() {
    if (_silent || _hasTentative) return;
    final md = documentToMarkdown(_controller.document);
    if (md == _markdown) return;
    _markdown = md;
    widget.onChanged(md);
  }

  @override
  void initState() {
    super.initState();
    _controller = QuillController(
      document: Document.fromDelta(markdownToDelta(widget.initialText)),
      selection: const TextSelection.collapsed(offset: 0),
    )..addListener(_onControllerChanged);
    _markdown = widget.initialText;
    _focus.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(NoteEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Skip sync while the user is editing or while tentative text is in
    // the document (the parent's text does not hold the preview).
    if (!_userEditing && !_hasTentative && widget.initialText != _markdown) {
      _load(widget.initialText);
    }
  }

  void _onFocusChange() {
    final focused = _focus.hasFocus;
    setState(() => _userEditing = focused);
    if (focused && _hasTentative) clearTentative();
    widget.onFocusChanged?.call(focused);
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onControllerChanged)
      ..dispose();
    _focus
      ..removeListener(_onFocusChange)
      ..dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: widget.shrinkWrap ? MainAxisSize.min : MainAxisSize.max,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text('Note', style: Theme.of(context).textTheme.titleSmall),
            const Spacer(),
            if (widget.canUndo)
              IconButton(
                icon: const Icon(Icons.undo, size: 16),
                tooltip: 'Undo',
                onPressed: widget.onUndo,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
              ),
            if (widget.isGenerating)
              const Padding(
                padding: EdgeInsets.only(left: 8),
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        if (widget.shrinkWrap)
          _buildField()
        else
          Expanded(child: _buildField()),
      ],
    );
  }

  Widget _buildField() {
    final theme = Theme.of(context);
    return Container(
      decoration: BoxDecoration(
        border: Border.all(
          color: widget.isGenerating
              ? theme.colorScheme.primary
              : theme.colorScheme.outlineVariant,
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      constraints: widget.shrinkWrap
          ? const BoxConstraints(minHeight: 6 * 13 * 1.5 + 20)
          : null,
      child: QuillEditor(
        controller: _controller,
        focusNode: _focus,
        scrollController: _scroll,
        config: QuillEditorConfig(
          // shrinkWrap: grow with content so the OUTER scrollable owns
          // all scrolling. Default: fill the bounded parent and scroll
          // internally (dictation layout).
          scrollable: !widget.shrinkWrap,
          expands: !widget.shrinkWrap,
          padding: const EdgeInsets.all(10),
          placeholder: 'Note will appear here...',
        ),
      ),
    );
  }
}

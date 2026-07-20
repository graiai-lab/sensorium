import 'package:flutter/material.dart';

/// Editable clinical note widget.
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
  late TextEditingController _controller;
  bool _userEditing = false;

  // Range occupied by tentative (preview) text. Null when no preview
  // is present. The range is a half-open [start, end) interval into
  // `_controller.text`.
  int? _tentativeStart;
  int? _tentativeEnd;

  bool get _hasTentative => _tentativeStart != null && _tentativeEnd != null;

  /// Whether the user is currently focused on the editor (actively editing).
  bool get isUserEditing => _userEditing;

  /// Insert text at the current cursor position (or replace
  /// the current selection). If no cursor is active, appends.
  void insertAtCursor(String text) {
    final selection = _controller.selection;
    final current = _controller.text;
    if (selection.isValid && selection.start >= 0) {
      final before = current.substring(0, selection.start);
      final after = current.substring(selection.end);
      final newText = '$before$text$after';
      _controller
        ..removeListener(_onTextChanged)
        ..text = newText
        ..selection = TextSelection.collapsed(
          offset: selection.start + text.length,
        )
        ..addListener(_onTextChanged);
      widget.onChanged(newText);
    } else {
      final newText = '$current$text';
      _controller
        ..removeListener(_onTextChanged)
        ..text = newText
        ..selection = TextSelection.collapsed(
          offset: newText.length,
        )
        ..addListener(_onTextChanged);
      widget.onChanged(newText);
    }
  }

  /// Place tentative (preview) text at the current cursor position.
  /// Rendered as a composing range (underline) to signal it's not yet
  /// committed. Subsequent calls replace the previous tentative text.
  /// No-op while the user is focused on the editor.
  /// Does NOT fire onChanged — tentative is not note content.
  void setTentative(String text) {
    if (_userEditing) return;

    final stripped = _stripTentativeText();
    final baseText = stripped.text;
    final insertAt = stripped.position;

    final newText =
        baseText.substring(0, insertAt) + text + baseText.substring(insertAt);
    final newStart = insertAt;
    final newEnd = insertAt + text.length;

    _controller
      ..removeListener(_onTextChanged)
      ..value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: newEnd),
        composing: TextRange(start: newStart, end: newEnd),
      )
      ..addListener(_onTextChanged);

    _tentativeStart = newStart;
    _tentativeEnd = newEnd;
  }

  /// Replace the current tentative range (if any) with finalized [text],
  /// clearing the composing state. Fires onChanged. If no tentative is
  /// active, inserts [text] at the current cursor (fallback to insert).
  void commitTentative(String text) {
    final stripped = _stripTentativeText();
    final baseText = stripped.text;
    final insertAt = stripped.position;

    final newText =
        baseText.substring(0, insertAt) + text + baseText.substring(insertAt);
    final cursorAt = insertAt + text.length;

    _controller
      ..removeListener(_onTextChanged)
      ..value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: cursorAt),
      )
      ..addListener(_onTextChanged);

    _tentativeStart = null;
    _tentativeEnd = null;
    widget.onChanged(newText);
  }

  /// Remove any tentative text from the editor and clear composing.
  /// Does not fire onChanged (tentative was never committed content).
  void clearTentative() {
    if (!_hasTentative) return;

    final stripped = _stripTentativeText();
    final baseText = stripped.text;
    final cursorAt = stripped.position;

    _controller
      ..removeListener(_onTextChanged)
      ..value = TextEditingValue(
        text: baseText,
        selection: TextSelection.collapsed(offset: cursorAt),
      )
      ..addListener(_onTextChanged);

    _tentativeStart = null;
    _tentativeEnd = null;
  }

  /// If a valid tentative range exists, returns the text with the
  /// tentative substring removed and the position where it was.
  /// Otherwise returns the current text and the cursor position
  /// (or end-of-text if no valid cursor). Used by set/commit/clear
  /// so each operates on a clean base regardless of prior state.
  _StrippedText _stripTentativeText() {
    final current = _controller.text;
    final start = _tentativeStart;
    final end = _tentativeEnd;
    if (start != null &&
        end != null &&
        start >= 0 &&
        end <= current.length &&
        start <= end) {
      final before = current.substring(0, start);
      final after = current.substring(end);
      return _StrippedText('$before$after', start);
    }
    final selection = _controller.selection;
    final cursorAt = (selection.isValid && selection.start >= 0)
        ? selection.start
        : current.length;
    return _StrippedText(current, cursorAt);
  }

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
    _controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(NoteEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Skip sync while the user is editing or while tentative text is
    // in the controller (the base text matches initialText but the
    // controller also holds the preview substring).
    if (!_userEditing &&
        !_hasTentative &&
        widget.initialText != _controller.text) {
      _controller
        ..removeListener(_onTextChanged)
        ..text = widget.initialText
        ..addListener(_onTextChanged);
    }
  }

  void _onTextChanged() {
    widget.onChanged(_controller.text);
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onTextChanged)
      ..dispose();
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
    return Container(
      decoration: BoxDecoration(
        border: Border.all(
          color: widget.isGenerating
              ? Theme.of(context).colorScheme.primary
              : Theme.of(context).colorScheme.outlineVariant,
        ),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Focus(
        onFocusChange: (focused) {
          setState(() => _userEditing = focused);
          if (focused && _hasTentative) {
            clearTentative();
          }
          widget.onFocusChanged?.call(focused);
        },
        child: TextField(
          controller: _controller,
          maxLines: null,
          // shrinkWrap: grow with content so the OUTER scrollable owns
          // all scrolling. Default: fill the bounded parent and scroll
          // internally (dictation layout).
          expands: !widget.shrinkWrap,
          minLines: widget.shrinkWrap ? 6 : null,
          textAlignVertical: TextAlignVertical.top,
          style: const TextStyle(
            fontSize: 13,
            height: 1.5,
            fontFamily: 'monospace',
          ),
          decoration: InputDecoration(
            contentPadding: const EdgeInsets.all(10),
            border: InputBorder.none,
            hintText: 'Note will appear here...',
            hintStyle: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

class _StrippedText {
  final String text;
  final int position;
  const _StrippedText(this.text, this.position);
}

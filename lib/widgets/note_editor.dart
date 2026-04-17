import 'package:flutter/material.dart';

/// Editable clinical note widget.
class NoteEditor extends StatefulWidget {
  final String initialText;
  final bool isGenerating;
  final ValueChanged<String> onChanged;
  final VoidCallback? onUndo;
  final bool canUndo;

  const NoteEditor({
    super.key,
    required this.initialText,
    this.isGenerating = false,
    required this.onChanged,
    this.onUndo,
    this.canUndo = false,
  });

  @override
  State<NoteEditor> createState() => NoteEditorState();
}

class NoteEditorState extends State<NoteEditor> {
  late TextEditingController _controller;
  bool _userEditing = false;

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

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
    _controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(NoteEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_userEditing && widget.initialText != _controller.text) {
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
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(
                color: widget.isGenerating
                    ? Colors.blue.shade300
                    : Colors.grey.shade300,
              ),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Focus(
              onFocusChange: (focused) {
                setState(() => _userEditing = focused);
              },
              child: TextField(
                controller: _controller,
                maxLines: null,
                expands: true,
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
                  hintStyle: TextStyle(color: Colors.grey.shade400),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/os.dart';
import '../wm/wm.dart';
import 'files/fs.dart';

/// A small plain-text editor: open/save, find, word wrap, line/column.
class EditorApp extends StatefulWidget {
  const EditorApp({super.key, required this.window});
  final WinEntry window;

  @override
  State<EditorApp> createState() => _EditorAppState();
}

class _EditorAppState extends State<EditorApp> {
  final os = NeneOS.I;
  final _ctl = TextEditingController();
  final _focus = FocusNode();
  final _findCtl = TextEditingController();
  final _scroll = ScrollController();
  String? _path;
  String _saved = '';
  bool _finding = false;
  String? _error;

  bool get dirty => _ctl.text != _saved;

  @override
  void initState() {
    super.initState();
    _ctl.addListener(_changed);
    final p = widget.window.args?['path'] as String?;
    if (p != null) _open(p);
    _title();
  }

  @override
  void dispose() {
    _ctl.dispose();
    _focus.dispose();
    _findCtl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    _title();
    setState(() {});
  }

  void _title() {
    final name = _path == null ? 'Untitled' : baseName(_path!);
    final t = '${dirty ? '• ' : ''}$name — Text Editor';
    if (widget.window.title != t) {
      widget.window.title = t;
      os.wm.touch();
    }
  }

  Future<void> _open(String p) async {
    try {
      final f = File(p);
      if (await f.length() > 8 * 1024 * 1024) throw const FileSystemException('File is too large (over 8 MB)');
      final bytes = await f.readAsBytes();
      if (bytes.take(4096).contains(0)) throw const FileSystemException('This looks like a binary file');
      final text = String.fromCharCodes(bytes); // fallback for invalid UTF-8
      String decoded;
      try {
        decoded = const Utf8Decoder().convert(bytes);
      } catch (_) {
        decoded = text;
      }
      setState(() {
        _path = p;
        _saved = decoded;
        _ctl.text = decoded;
        _error = null;
      });
    } on FileSystemException catch (e) {
      setState(() {
        _path = p;
        _error = e.osError?.message ?? e.message;
      });
    }
    _title();
  }

  Future<bool> _save({bool as = false}) async {
    var p = _path;
    if (p == null || as) {
      final ctl = TextEditingController(text: p ?? '${os.userHome}/Documents/Untitled.txt');
      p = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Save as'),
          content: SizedBox(
            width: 420,
            child: TextField(
              controller: ctl,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'File path'),
              onSubmitted: (v) => Navigator.pop(c, v.trim()),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Save')),
          ],
        ),
      );
      if (p == null || p.isEmpty) return false;
    }
    try {
      await File(p).writeAsString(_ctl.text);
      setState(() {
        _path = p;
        _saved = _ctl.text;
      });
      _title();
      return true;
    } on FileSystemException catch (e) {
      os.notify('Text Editor', 'Could not save: ${e.osError?.message ?? e.message}', icon: Icons.error_outline);
      return false;
    }
  }

  void _findNext({bool back = false}) {
    final q = _findCtl.text;
    if (q.isEmpty) return;
    final text = _ctl.text.toLowerCase();
    final ql = q.toLowerCase();
    final pos = _ctl.selection.isValid ? (back ? _ctl.selection.start : _ctl.selection.end) : 0;
    var i = back ? text.lastIndexOf(ql, pos > 0 ? pos - 1 : 0) : text.indexOf(ql, pos);
    if (i < 0) i = back ? text.lastIndexOf(ql) : text.indexOf(ql); // wrap around
    if (i < 0) {
      os.notify('Text Editor', 'No matches for “$q”', icon: Icons.search_off);
      return;
    }
    _ctl.selection = TextSelection(baseOffset: i, extentOffset: i + q.length);
    _focus.requestFocus();
  }

  (int, int) get _lineCol {
    final o = _ctl.selection.isValid ? _ctl.selection.extentOffset : 0;
    final before = _ctl.text.substring(0, o.clamp(0, _ctl.text.length));
    final line = '\n'.allMatches(before).length + 1;
    final col = o - (before.lastIndexOf('\n') + 1) + 1;
    return (line, col);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = os.prefs;
    final (line, col) = _lineCol;
    final lines = '\n'.allMatches(_ctl.text).length + 1;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () => _save(),
        const SingleActivator(LogicalKeyboardKey.keyS, control: true, shift: true): () => _save(as: true),
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () => setState(() => _finding = true),
        const SingleActivator(LogicalKeyboardKey.f3): () => _findNext(),
        const SingleActivator(LogicalKeyboardKey.f3, shift: true): () => _findNext(back: true),
        const SingleActivator(LogicalKeyboardKey.equal, control: true): () =>
            os.updatePrefs((p) => p.editorFontSize = (p.editorFontSize + 1).clamp(9, 32)),
        const SingleActivator(LogicalKeyboardKey.minus, control: true): () =>
            os.updatePrefs((p) => p.editorFontSize = (p.editorFontSize - 1).clamp(9, 32)),
      },
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(children: [
            TextButton.icon(
              onPressed: () => os.openApp('files', args: {'path': _path ?? '${os.userHome}/Documents'}),
              icon: const Icon(Icons.folder_open_outlined, size: 18),
              label: const Text('Open…'),
            ),
            TextButton.icon(
              onPressed: dirty || _path == null ? () => _save() : null,
              icon: const Icon(Icons.save_outlined, size: 18),
              label: const Text('Save'),
            ),
            TextButton(onPressed: () => _save(as: true), child: const Text('Save as…')),
            const Spacer(),
            IconButton(
              tooltip: 'Find (Ctrl+F)',
              iconSize: 20,
              onPressed: () => setState(() => _finding = !_finding),
              icon: const Icon(Icons.search),
            ),
            IconButton(
              tooltip: p.editorWrap ? 'Word wrap: on' : 'Word wrap: off',
              iconSize: 20,
              isSelected: p.editorWrap,
              onPressed: () => os.updatePrefs((p) => p.editorWrap = !p.editorWrap),
              icon: const Icon(Icons.wrap_text),
            ),
          ]),
        ),
        if (_finding)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _findCtl,
                  autofocus: true,
                  style: const TextStyle(fontSize: 13),
                  decoration: const InputDecoration(isDense: true, hintText: 'Find', prefixIcon: Icon(Icons.search, size: 18)),
                  onSubmitted: (_) => _findNext(),
                ),
              ),
              IconButton(onPressed: () => _findNext(back: true), icon: const Icon(Icons.keyboard_arrow_up)),
              IconButton(onPressed: _findNext, icon: const Icon(Icons.keyboard_arrow_down)),
              IconButton(onPressed: () => setState(() => _finding = false), icon: const Icon(Icons.close, size: 18)),
            ]),
          ),
        Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.5)),
        Expanded(
          child: _error != null
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.error_outline, size: 44, color: scheme.error),
                    const SizedBox(height: 8),
                    Text('Can’t open ${_path == null ? 'file' : baseName(_path!)}'),
                    Text(_error!, style: TextStyle(color: scheme.onSurfaceVariant)),
                  ]),
                )
              : LayoutBuilder(
                  builder: (context, c) {
                    final field = TextField(
                      controller: _ctl,
                      focusNode: _focus,
                      autofocus: true,
                      maxLines: null,
                      expands: p.editorWrap,
                      keyboardType: TextInputType.multiline,
                      style: TextStyle(fontFamily: 'monospace', fontSize: p.editorFontSize, height: 1.35),
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.all(12),
                      ),
                    );
                    if (p.editorWrap) return field;
                    // no wrap: wide, horizontally scrollable editor
                    return SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(width: c.maxWidth * 3, height: c.maxHeight, child: SingleChildScrollView(child: field)),
                    );
                  },
                ),
        ),
        Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          color: scheme.surfaceContainerLow,
          child: Row(children: [
            Expanded(
              child: Text(_path ?? 'Not saved yet',
                  overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
            ),
            Text('Ln $line, Col $col  ·  $lines lines  ·  ${_ctl.text.length} chars  ·  UTF-8',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ]),
        ),
      ]),
    );
  }
}

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/os.dart';
import '../core/wallpaper.dart';
import '../wm/wm.dart';
import 'files/fs.dart';

/// Image viewer: zoom/pan, rotate, previous/next image in the same folder.
class ViewerApp extends StatefulWidget {
  const ViewerApp({super.key, required this.window});
  final WinEntry window;

  @override
  State<ViewerApp> createState() => _ViewerAppState();
}

class _ViewerAppState extends State<ViewerApp> {
  final os = NeneOS.I;
  final _tc = TransformationController();
  List<String> _siblings = [];
  int _index = 0;
  int _turns = 0;
  Size? _imageSize;
  int _bytes = 0;

  String? get path => _siblings.isEmpty ? null : _siblings[_index];

  @override
  void initState() {
    super.initState();
    final p = widget.window.args?['path'] as String?;
    if (p != null) _load(p);
  }

  @override
  void dispose() {
    _tc.dispose();
    super.dispose();
  }

  Future<void> _load(String p) async {
    final dir = dirName(p);
    final list = <String>[];
    try {
      await for (final e in Directory(dir).list()) {
        if (e is File && isViewableImage(baseName(e.path))) list.add(e.path);
      }
    } catch (_) {}
    list.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (!list.contains(p)) list.insert(0, p);
    setState(() {
      _siblings = list;
      _index = list.indexOf(p);
    });
    _show();
  }

  Future<void> _show() async {
    final p = path;
    if (p == null) return;
    _tc.value = Matrix4.identity();
    _turns = 0;
    _imageSize = null;
    widget.window.title = '${baseName(p)} — Image Viewer';
    os.wm.touch();
    try {
      _bytes = await File(p).length();
      final data = await File(p).readAsBytes();
      final img = await decodeImageFromList(data);
      if (mounted && path == p) setState(() => _imageSize = Size(img.width.toDouble(), img.height.toDouble()));
      img.dispose();
    } catch (_) {}
    if (mounted) setState(() {});
  }

  void _step(int d) {
    if (_siblings.length < 2) return;
    setState(() => _index = (_index + d) % _siblings.length);
    _show();
  }

  void _zoom(double f) {
    final m = _tc.value.clone()..scaleByDouble(f, f, 1, 1);
    _tc.value = m;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final p = path;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(-1),
        const SingleActivator(LogicalKeyboardKey.space): () => _step(1),
        const SingleActivator(LogicalKeyboardKey.keyR): () => setState(() => _turns++),
        const SingleActivator(LogicalKeyboardKey.keyR, shift: true): () => setState(() => _turns--),
        const SingleActivator(LogicalKeyboardKey.equal): () => _zoom(1.25),
        const SingleActivator(LogicalKeyboardKey.minus): () => _zoom(0.8),
        const SingleActivator(LogicalKeyboardKey.digit0): () => _tc.value = Matrix4.identity(),
      },
      child: Focus(
        autofocus: true,
        child: Column(children: [
          Expanded(
            child: Container(
              color: const Color(0xFF0E0C12),
              child: p == null
                  ? Center(child: Text('No image', style: TextStyle(color: scheme.onSurfaceVariant)))
                  : InteractiveViewer(
                      transformationController: _tc,
                      minScale: 0.1,
                      maxScale: 20,
                      child: Center(
                        child: RotatedBox(
                          quarterTurns: _turns,
                          child: Image.file(
                            File(p),
                            key: ValueKey(p),
                            fit: BoxFit.contain,
                            filterQuality: FilterQuality.medium,
                            errorBuilder: (_, _, _) => Text('Can’t display this image',
                                style: TextStyle(color: scheme.onSurfaceVariant)),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
          Container(
            height: 44,
            color: scheme.surfaceContainerLow,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(children: [
              IconButton(tooltip: 'Previous (←)', onPressed: () => _step(-1), icon: const Icon(Icons.chevron_left)),
              IconButton(tooltip: 'Next (→)', onPressed: () => _step(1), icon: const Icon(Icons.chevron_right)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  p == null
                      ? ''
                      : '${baseName(p)}  ·  ${_index + 1} of ${_siblings.length}'
                          '${_imageSize == null ? '' : '  ·  ${_imageSize!.width.toInt()} × ${_imageSize!.height.toInt()}'}'
                          '  ·  ${formatSize(_bytes)}',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ),
              IconButton(tooltip: 'Zoom out (−)', onPressed: () => _zoom(0.8), icon: const Icon(Icons.zoom_out)),
              IconButton(
                  tooltip: 'Fit (0)', onPressed: () => _tc.value = Matrix4.identity(), icon: const Icon(Icons.fit_screen)),
              IconButton(tooltip: 'Zoom in (+)', onPressed: () => _zoom(1.25), icon: const Icon(Icons.zoom_in)),
              IconButton(
                  tooltip: 'Rotate (R)', onPressed: () => setState(() => _turns++), icon: const Icon(Icons.rotate_right)),
              IconButton(
                tooltip: 'Set as wallpaper',
                onPressed: p == null ? null : () => setWallpaperFrom(p),
                icon: const Icon(Icons.wallpaper),
              ),
              IconButton(
                tooltip: 'Show in Files',
                onPressed: p == null ? null : () => os.openApp('files', args: {'path': dirName(p)}),
                icon: const Icon(Icons.folder_open_outlined),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

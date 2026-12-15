import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../apps/files/fs.dart';
import '../core/apps.dart';
import '../core/os.dart';
import '../core/wallpaper.dart';
import '../core/wine.dart';
import 'widgets.dart';

/// The desktop is a real folder: ~/Desktop of the signed-in account. Apps on
/// it are `.desktop` entries (NeneOS's own apps carry `X-Nene-App=<id>`), and
/// any other file or folder dropped there shows too. Icons sit on a grid and
/// can be dragged; their places are kept in ~/.config/nene/desktop-layout.
class DesktopModel extends ChangeNotifier {
  DesktopModel._();
  static final I = DesktopModel._();

  String? dir;
  List<DesktopItem> items = [];
  final Map<String, math.Point<int>> cells = {};
  StreamSubscription<FileSystemEvent>? _watch;
  Timer? _debounce;

  String get _layoutFile => '${dirName(dir!)}/.config/nene/desktop-layout';

  /// Called whenever the account may have changed.
  void attach(String home) {
    final d = '$home/Desktop';
    if (d == dir) return;
    dir = d;
    _watch?.cancel();
    items = [];
    cells.clear();
    () async {
      await Directory(d).create(recursive: true);
      await _seed(home, d);
      _loadLayout();
      await reload();
      try {
        _watch = Directory(d).watch().listen((_) {
          _debounce?.cancel();
          _debounce = Timer(const Duration(milliseconds: 250), reload);
        });
      } catch (_) {}
    }();
  }

  /// First time: an empty desktop, except "Install NeneOS" on the live USB
  /// (and recovery). On an installed system that shortcut is taken away
  /// again, whatever put it there.
  Future<void> _seed(String home, String d) async {
    final installer = NeneOS.I.apps.get('installer');
    final offerInstall = installer != null && !installer.hidden;
    final f = File('$d/installer.desktop');
    if (!offerInstall) {
      try {
        if (f.existsSync() && f.readAsStringSync().contains('X-Nene-App=installer')) f.deleteSync();
      } catch (_) {}
    }
    final marker = File('$home/.config/nene/desktop-seeded');
    if (marker.existsSync()) return;
    if (offerInstall && !f.existsSync()) {
      f.writeAsStringSync(launcherEntry('installer'));
      cells['installer.desktop'] = const math.Point(0, 0);
    }
    marker.parent.createSync(recursive: true);
    marker.writeAsStringSync('1\n');
    _saveLayout();
  }

  /// A `.desktop` entry for a NeneOS app id ('files', or 'linux:<id>').
  static String launcherEntry(String id) {
    final os = NeneOS.I;
    if (id.startsWith('linux:')) {
      final a = os.apps.linuxById(id.substring(6));
      return '[Desktop Entry]\nType=Application\nName=${a?.name ?? id.substring(6)}\n'
          'Exec=${a?.exec ?? ''}\n${a?.iconName == null ? '' : 'Icon=${a!.iconName}\n'}X-Nene-App=$id\n';
    }
    final a = os.apps.get(id);
    return '[Desktop Entry]\nType=Application\nName=${a?.name ?? id}\nExec=nene-open $id\nX-Nene-App=$id\n';
  }

  Future<void> reload() async {
    final d = dir;
    if (d == null) return;
    final out = <DesktopItem>[];
    try {
      for (final i in await FsOps.list(d)) {
        if (i.hidden) continue;
        out.add(DesktopItem.from(i));
      }
    } catch (_) {}
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (d != dir) return;
    items = out;
    cells.removeWhere((k, _) => !items.any((i) => i.fileName == k));
    notifyListeners();
  }

  void _loadLayout() {
    cells.clear();
    try {
      for (final l in File(_layoutFile).readAsLinesSync()) {
        final p = l.split('\t');
        if (p.length != 3) continue;
        cells[p[2]] = math.Point(int.parse(p[0]), int.parse(p[1]));
      }
    } catch (_) {}
  }

  void _saveLayout() {
    try {
      final f = File(_layoutFile);
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(cells.entries.map((e) => '${e.value.x}\t${e.value.y}\t${e.key}').join('\n'));
    } catch (_) {}
  }

  /// Give every item a cell: kept ones stay, new ones fill the first free
  /// cell (top to bottom, then the next column).
  Map<String, math.Point<int>> place(int cols, int rows) {
    final used = <math.Point<int>>{};
    final out = <String, math.Point<int>>{};
    for (final i in items) {
      final c = cells[i.fileName];
      if (c != null && c.x < cols && c.y < rows && !used.contains(c)) {
        out[i.fileName] = c;
        used.add(c);
      }
    }
    var changed = false;
    for (final i in items) {
      if (out.containsKey(i.fileName)) continue;
      final c = _free(used, cols, rows, const math.Point(0, 0), columnFirst: true);
      out[i.fileName] = c;
      used.add(c);
      if (cells[i.fileName] != c) {
        cells[i.fileName] = c;
        changed = true;
      }
    }
    if (changed) _saveLayout();
    return out;
  }

  static math.Point<int> _free(Set<math.Point<int>> used, int cols, int rows, math.Point<int> near, {bool columnFirst = false}) {
    if (columnFirst) {
      for (var x = 0; x < cols; x++) {
        for (var y = 0; y < rows; y++) {
          final p = math.Point(x, y);
          if (!used.contains(p)) return p;
        }
      }
      return math.Point(cols - 1, rows - 1);
    }
    math.Point<int>? best;
    var bd = 1 << 30;
    for (var x = 0; x < cols; x++) {
      for (var y = 0; y < rows; y++) {
        final p = math.Point(x, y);
        if (used.contains(p)) continue;
        final d = (p.x - near.x) * (p.x - near.x) + (p.y - near.y) * (p.y - near.y);
        if (d < bd) {
          bd = d;
          best = p;
        }
      }
    }
    return best ?? near;
  }

  /// Move [names] by a whole number of cells; anything landing on another
  /// icon takes the nearest free cell instead.
  void move(Iterable<String> names, int dx, int dy, int cols, int rows) {
    final placed = place(cols, rows);
    final moving = names.toSet();
    final used = {for (final e in placed.entries) if (!moving.contains(e.key)) e.value};
    for (final n in moving) {
      final c = placed[n];
      if (c == null) continue;
      final want = math.Point((c.x + dx).clamp(0, cols - 1), (c.y + dy).clamp(0, rows - 1));
      final got = used.contains(want) ? _free(used, cols, rows, want) : want;
      cells[n] = got;
      used.add(got);
    }
    _saveLayout();
    notifyListeners();
  }

  void arrange({bool byType = false}) {
    final sorted = List.of(items);
    if (byType) {
      int rank(DesktopItem i) => i.isLauncher ? 0 : (i.item.isDir ? 1 : 2);
      sorted.sort((a, b) {
        final r = rank(a).compareTo(rank(b));
        return r != 0 ? r : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    }
    cells.clear();
    // left in the item order: place() fills them in
    items = sorted;
    _saveLayout();
    notifyListeners();
  }
}

/// One icon: a launcher (.desktop) or a plain file/folder.
class DesktopItem {
  DesktopItem(this.item, {required this.name, this.appId, this.exec, this.icon});
  final FsItem item;
  final String name;
  final String? appId; // X-Nene-App
  final String? exec;
  final String? icon;

  String get path => item.path;
  String get fileName => item.name;
  bool get isLauncher => item.name.endsWith('.desktop') && !item.isDir;

  factory DesktopItem.from(FsItem i) {
    if (!i.name.endsWith('.desktop') || i.isDir) return DesktopItem(i, name: i.name);
    final m = readDesktopEntry(i.path);
    var name = m['Name'] ?? i.name.substring(0, i.name.length - 8);
    return DesktopItem(i, name: name, appId: m['X-Nene-App'], exec: m['Exec'], icon: m['Icon']);
  }
}

/// [Desktop Entry] keys of a .desktop file, with the string escapes undone.
Map<String, String> readDesktopEntry(String path) {
  final m = <String, String>{};
  try {
    var inEntry = false;
    for (final raw in File(path).readAsLinesSync()) {
      final line = raw.trim();
      if (line.startsWith('[')) {
        inEntry = line == '[Desktop Entry]';
        continue;
      }
      if (!inEntry || line.startsWith('#')) continue;
      final i = line.indexOf('=');
      if (i <= 0) continue;
      final k = line.substring(0, i).trim();
      if (m.containsKey(k)) continue;
      m[k] = line.substring(i + 1).trim().replaceAllMapped(RegExp(r'\\(.)'), (x) => switch (x[1]) {
            's' => ' ',
            't' => '\t',
            'n' => '\n',
            '\\' => '\\',
            _ => x[0]!,
          });
    }
  } catch (_) {}
  return m;
}

// --------------------------------------------------------------------- widget

const _cellW = 96.0, _cellH = 104.0, _pad = 12.0;

class DesktopIcons extends StatefulWidget {
  const DesktopIcons({super.key});

  @override
  State<DesktopIcons> createState() => _DesktopIconsState();
}

class _DesktopIconsState extends State<DesktopIcons> {
  final model = DesktopModel.I;
  NeneOS get os => NeneOS.I;
  final Set<String> _selected = {};

  // dragging icons
  String? _dragging;
  Offset _dragDelta = Offset.zero;

  // rubber band
  Offset? _bandStart, _bandEnd;

  @override
  Widget build(BuildContext context) {
    model.attach(os.userHome);
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) => LayoutBuilder(builder: (context, box) {
        final cols = math.max(1, ((box.maxWidth - _pad * 2) / _cellW).floor());
        final rows = math.max(1, ((box.maxHeight - _pad * 2) / _cellH).floor());
        final placed = model.place(cols, rows);
        Offset at(math.Point<int> c) => Offset(_pad + c.x * _cellW, _pad + c.y * _cellH);
        final band = _bandStart == null || _bandEnd == null ? null : Rect.fromPoints(_bandStart!, _bandEnd!);
        final moving = _dragging == null ? const <String>{} : (_selected.contains(_dragging) ? _selected : {_dragging!});
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => setState(_selected.clear),
          onSecondaryTapDown: (d) => _backgroundMenu(d.globalPosition, d.localPosition, cols, rows),
          onPanStart: (d) => setState(() {
            _bandStart = d.localPosition;
            _bandEnd = d.localPosition;
            if (!HardwareKeyboard.instance.isControlPressed) _selected.clear();
          }),
          onPanUpdate: (d) => setState(() {
            _bandEnd = d.localPosition;
            final r = Rect.fromPoints(_bandStart!, _bandEnd!);
            for (final i in model.items) {
              final c = placed[i.fileName];
              if (c == null) continue;
              final ir = at(c) & const Size(_cellW - 4, _cellH - 4);
              if (r.overlaps(ir)) {
                _selected.add(i.fileName);
              } else if (!HardwareKeyboard.instance.isControlPressed) {
                _selected.remove(i.fileName);
              }
            }
          }),
          onPanEnd: (_) => setState(() => _bandStart = _bandEnd = null),
          child: Stack(children: [
            const Positioned.fill(child: SizedBox.expand()),
            for (final i in model.items)
              if (placed[i.fileName] != null)
                Positioned(
                  left: at(placed[i.fileName]!).dx + (moving.contains(i.fileName) ? _dragDelta.dx : 0),
                  top: at(placed[i.fileName]!).dy + (moving.contains(i.fileName) ? _dragDelta.dy : 0),
                  width: _cellW - 4,
                  child: _icon(i, cols, rows),
                ),
            if (band != null)
              Positioned.fromRect(
                rect: band,
                child: IgnorePointer(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.18),
                      border: Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.8)),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
              ),
          ]),
        );
      }),
    );
  }

  Widget _icon(DesktopItem i, int cols, int rows) {
    final sel = _selected.contains(i.fileName);
    final dragging = _dragging != null && (i.fileName == _dragging || (sel && _selected.contains(_dragging)));
    return GestureDetector(
      onTap: () => setState(() {
        if (HardwareKeyboard.instance.isControlPressed) {
          sel ? _selected.remove(i.fileName) : _selected.add(i.fileName);
        } else {
          _selected
            ..clear()
            ..add(i.fileName);
        }
      }),
      onDoubleTap: () => _open(i),
      onSecondaryTapDown: (d) {
        if (!sel) {
          setState(() {
            _selected
              ..clear()
              ..add(i.fileName);
          });
        }
        _itemMenu(i, d.globalPosition);
      },
      onPanStart: (_) => setState(() {
        if (!sel) {
          _selected
            ..clear()
            ..add(i.fileName);
        }
        _dragging = i.fileName;
        _dragDelta = Offset.zero;
      }),
      onPanUpdate: (d) => setState(() => _dragDelta += d.delta),
      onPanEnd: (_) {
        final dx = (_dragDelta.dx / _cellW).round(), dy = (_dragDelta.dy / _cellH).round();
        final names = _selected.contains(_dragging) ? Set.of(_selected) : {_dragging!};
        setState(() {
          _dragging = null;
          _dragDelta = Offset.zero;
        });
        if (dx != 0 || dy != 0) model.move(names, dx, dy, cols, rows);
      },
      child: Opacity(
        opacity: dragging ? 0.75 : (i.item.hidden ? 0.6 : 1),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          decoration: BoxDecoration(
            color: sel ? Colors.white.withValues(alpha: 0.18) : Colors.transparent,
            border: Border.all(color: sel ? Colors.white.withValues(alpha: 0.35) : Colors.transparent),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(width: 44, height: 44, child: _image(i, 44)),
              const SizedBox(height: 6),
              Text(
                i.name,
                maxLines: sel ? 4 : 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  shadows: [Shadow(color: Colors.black87, blurRadius: 4)],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _image(DesktopItem i, double size) {
    if (i.isLauncher) {
      final id = i.appId;
      if (id != null && (id.startsWith('linux:') ? os.apps.linuxById(id.substring(6)) != null : os.apps.get(id) != null)) {
        return AppIdIcon(id, size: size);
      }
      final base = i.fileName.substring(0, i.fileName.length - 8);
      final la = os.apps.linuxById(base);
      if (la != null && la.iconPath != null) return LinuxIcon(app: la, size: size);
      final p = i.icon == null ? null : (i.icon!.startsWith('/') ? i.icon : AppRegistry.resolveIcon(i.icon!));
      if (p != null && File(p).existsSync()) {
        return p.endsWith('.svg')
            ? SvgPicture.file(File(p), width: size, height: size)
            : Image.file(File(p), width: size, height: size, filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => LinuxIcon(fallbackName: i.name, size: size));
      }
      return LinuxIcon(fallbackName: i.name, size: size);
    }
    final f = i.item;
    final icon = Icon(kindIcon(f.kind), size: size, color: kindColor(f.kind));
    if (f.kind == FileKind.image && isViewableImage(f.name) && f.size < 30 * 1024 * 1024) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Image.file(File(f.path), width: size, height: size, fit: BoxFit.cover, cacheWidth: (size * 2).round(),
            errorBuilder: (_, _, _) => icon),
      );
    }
    if (f.kind == FileKind.windows) {
      return FutureBuilder<String?>(
        future: WineService.I.iconFor(f.path),
        builder: (_, s) => s.data == null ? icon : Image.file(File(s.data!), width: size, height: size),
      );
    }
    return icon;
  }

  // ------------------------------------------------------------------ actions

  void _open(DesktopItem i) {
    if (i.isLauncher) {
      final id = i.appId;
      if (id != null && (id.startsWith('linux:') || os.apps.get(id) != null)) {
        os.openApp(id);
        return;
      }
      final exec = i.exec;
      if (exec == null || exec.isEmpty) {
        os.notify('Can’t open “${i.name}”', 'The shortcut has no command.', icon: Icons.error_outline);
        return;
      }
      final cmd = exec.replaceAll(RegExp(r'\s*%[fFuUdDnNickvm]'), '').replaceAll('%%', '%').trim();
      os.launchCommand(cmd, i.name);
      return;
    }
    if (i.item.isDir) {
      os.openApp('files', args: {'path': i.path});
    } else if (!openFile(i.path)) {
      os.openApp('files', args: {'path': model.dir});
    }
  }

  List<DesktopItem> get _sel => model.items.where((i) => _selected.contains(i.fileName)).toList();

  PopupMenuEntry<String> _item(String v, IconData icon, String label, {bool enabled = true}) => PopupMenuItem<String>(
        value: v,
        enabled: enabled,
        height: 38,
        child: Row(children: [Icon(icon, size: 18), const SizedBox(width: 12), Text(label)]),
      );

  Future<void> _itemMenu(DesktopItem i, Offset at) async {
    final many = _sel.length > 1;
    final r = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        _item('open', Icons.open_in_new, many ? 'Open ${_sel.length} items' : 'Open'),
        if (!many && !i.isLauncher && !i.item.isDir) _item('openwith', Icons.apps, 'Open with…'),
        if (!many) _item('location', Icons.folder_open_outlined, 'Show in Files'),
        if (!many && !i.isLauncher && !i.item.isDir && isViewableImage(i.item.name))
          _item('wallpaper', Icons.wallpaper, 'Set as wallpaper'),
        const PopupMenuDivider(),
        _item('cut', Icons.content_cut, 'Cut'),
        _item('copy', Icons.content_copy, 'Copy'),
        if (!many) _item('rename', Icons.drive_file_rename_outline, 'Rename'),
        const PopupMenuDivider(),
        _item('trash', Icons.delete_outline, i.isLauncher && !many ? 'Remove from desktop' : 'Move to Trash'),
      ],
    );
    final sel = _sel;
    switch (r) {
      case 'open':
        for (final s in sel) {
          _open(s);
        }
      case 'openwith':
        _openWith(i.path);
      case 'wallpaper':
        setWallpaperFrom(i.path);
      case 'location':
        os.openApp('files', args: {'path': model.dir});
      case 'cut' || 'copy':
        FileClipboard.I.set(sel.map((s) => s.path).toList(), cut: r == 'cut');
      case 'rename':
        _rename(i);
      case 'trash':
        for (final s in sel) {
          try {
            await Trash(os.userHome).trash(s.path);
          } catch (e) {
            os.notify('Couldn’t remove “${s.name}”', '$e', icon: Icons.error_outline);
          }
        }
        setState(_selected.clear);
        model.reload();
    }
  }

  Future<void> _backgroundMenu(Offset at, Offset local, int cols, int rows) async {
    setState(_selected.clear);
    final clip = FileClipboard.I;
    final r = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        _item('folder', Icons.create_new_folder_outlined, 'New folder'),
        _item('text', Icons.note_add_outlined, 'New text document'),
        _item('shortcut', Icons.add_link, 'New app shortcut…'),
        _item('paste', Icons.content_paste, 'Paste', enabled: !clip.isEmpty),
        const PopupMenuDivider(),
        _item('name', Icons.sort_by_alpha, 'Arrange by name'),
        _item('type', Icons.category_outlined, 'Arrange by type'),
        _item('refresh', Icons.refresh, 'Refresh'),
        const PopupMenuDivider(),
        _item('files', Icons.folder_open_outlined, 'Open in Files'),
        _item('term', Icons.terminal, 'Open in Terminal'),
        const PopupMenuDivider(),
        _item('display', Icons.monitor_outlined, 'Display settings'),
        _item('personalize', Icons.palette_outlined, 'Personalize'),
      ],
    );
    final d = model.dir!;
    // new things go where you right-clicked
    void putAt(String name) {
      final c = math.Point(((local.dx - _pad) / _cellW).floor().clamp(0, cols - 1), ((local.dy - _pad) / _cellH).floor().clamp(0, rows - 1));
      final taken = model.place(cols, rows).values.toSet();
      model.cells[name] = taken.contains(c) ? DesktopModel._free(taken, cols, rows, c) : c;
      model._saveLayout();
    }

    switch (r) {
      case 'folder':
        final n = FsOps.uniqueName(d, 'New folder');
        putAt(n);
        await Directory('$d/$n').create();
        await model.reload();
        _renameByName(n);
      case 'text':
        final n = FsOps.uniqueName(d, 'New document.txt');
        putAt(n);
        await File('$d/$n').create();
        await model.reload();
        _renameByName(n);
      case 'shortcut':
        final id = await _pickApp();
        if (id == null) return;
        final n = FsOps.uniqueName(d, '${id.replaceAll(':', '-')}.desktop');
        putAt(n);
        await File('$d/$n').writeAsString(DesktopModel.launcherEntry(id));
        await model.reload();
      case 'paste':
        for (final p in clip.paths) {
          try {
            putAt(FsOps.uniqueName(d, baseName(p)));
            clip.cut ? await FsOps.move(p, d) : await FsOps.copy(p, d);
          } catch (e) {
            os.notify('Couldn’t paste “${baseName(p)}”', '$e', icon: Icons.error_outline);
          }
        }
        if (clip.cut) clip.clear();
        await model.reload();
      case 'name':
        model.arrange();
      case 'type':
        model.arrange(byType: true);
      case 'refresh':
        model.reload();
      case 'files':
        os.openApp('files', args: {'path': d});
      case 'term':
        os.openApp('terminal', args: {'cwd': d});
      case 'display':
        os.pendingSettingsPage = 'system';
        os.openApp('settings');
      case 'personalize':
        os.pendingSettingsPage = 'personalization';
        os.openApp('settings');
    }
  }

  Future<void> _openWith(String path) async {
    final handlers = handlersFor(path, all: true);
    final id = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Open “${baseName(path)}” with'),
        content: SizedBox(
          width: 380,
          height: 340,
          child: handlers.isEmpty
              ? const Center(child: Text('No app can open this file.'))
              : ListView(children: [
                  for (final h in handlers)
                    ListTile(
                      leading: h.linux != null
                          ? LinuxIcon(app: h.linux, size: 32)
                          : h.builtin != null
                              ? BuiltinIcon(h.builtin!, size: 32)
                              : const Icon(Icons.window_outlined, size: 32),
                      title: Text(h.name),
                      onTap: () => Navigator.pop(ctx, h.id),
                    ),
                ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
      ),
    );
    if (id != null) openFile(path, handlerId: id);
  }

  void _renameByName(String fileName) {
    final i = model.items.where((x) => x.fileName == fileName).firstOrNull;
    if (i != null) _rename(i);
  }

  Future<void> _rename(DesktopItem i) async {
    final c = TextEditingController(text: i.name);
    if (!i.isLauncher && !i.item.isDir && i.name.contains('.')) {
      c.selection = TextSelection(baseOffset: 0, extentOffset: i.name.lastIndexOf('.'));
    } else {
      c.selection = TextSelection(baseOffset: 0, extentOffset: i.name.length);
    }
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(i.isLauncher ? 'Rename shortcut' : 'Rename'),
        content: SizedBox(
          width: 360,
          child: TextField(controller: c, autofocus: true, onSubmitted: (v) => Navigator.pop(ctx, v)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Rename')),
        ],
      ),
    );
    final name = v?.trim();
    if (name == null || name.isEmpty || name == i.name) return;
    try {
      if (i.isLauncher) {
        // the shortcut's label is its Name=; the file keeps its name
        final f = File(i.path);
        final lines = f.readAsLinesSync();
        var done = false, inEntry = false;
        for (var k = 0; k < lines.length; k++) {
          final t = lines[k].trim();
          if (t.startsWith('[')) inEntry = t == '[Desktop Entry]';
          if (inEntry && !done && t.startsWith('Name=')) {
            lines[k] = 'Name=$name';
            done = true;
          }
        }
        if (!done) lines.insert(lines.indexWhere((l) => l.trim() == '[Desktop Entry]') + 1, 'Name=$name');
        f.writeAsStringSync('${lines.join('\n')}\n');
      } else {
        if (name.contains('/')) throw 'A name can’t contain “/”.';
        final old = i.fileName;
        await FsOps.rename(i.path, name);
        final c0 = model.cells.remove(old);
        if (c0 != null) model.cells[name] = c0;
        model._saveLayout();
      }
      await model.reload();
    } catch (e) {
      os.notify('Couldn’t rename “${i.name}”', '$e', icon: Icons.error_outline);
    }
  }

  Future<String?> _pickApp() {
    final ids = [
      for (final a in os.apps.visible) a.id,
      if (os.x11.enabled) for (final a in os.apps.linux) 'linux:${a.id}',
    ];
    final q = ValueNotifier('');
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New app shortcut'),
        content: SizedBox(
          width: 420,
          height: 440,
          child: Column(children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search apps'),
              onChanged: (v) => q.value = v.toLowerCase(),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ValueListenableBuilder(
                valueListenable: q,
                builder: (_, query, _) {
                  final list = ids.where((id) => appIdName(id).toLowerCase().contains(query)).toList();
                  return ListView(children: [
                    for (final id in list)
                      ListTile(
                        leading: AppIdIcon(id, size: 32),
                        title: Text(appIdName(id)),
                        subtitle: id.startsWith('linux:') ? const Text('Linux app') : null,
                        onTap: () => Navigator.pop(ctx, id),
                      ),
                  ]);
                },
              ),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
      ),
    );
  }
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/wine.dart';
import '../../core/disks.dart';
import '../../core/os.dart';
import '../../core/wallpaper.dart';
import '../../shell/widgets.dart';
import '../../wm/wm.dart';
import 'fs.dart';

/// One tab: a folder with its own history, selection and search.
class _Tab {
  _Tab(this.path);

  String path;
  final List<String> back = [];
  final List<String> fwd = [];
  List<FsItem> items = [];
  bool loading = false;
  String? error;
  final Set<String> selected = {};
  String? anchor;
  String filter = '';
  bool deepSearch = false;
  List<FsItem>? searchResults;
  StreamSubscription<FileSystemEntity>? searchSub;
  StreamSubscription<FileSystemEvent>? watch;
  Timer? watchDebounce;
  final ScrollController scroll = ScrollController();

  String get title => path == '/'
      ? 'File System'
      : path == NeneOS.I.userHome
      ? 'Home'
      : baseName(path);

  void dispose() {
    searchSub?.cancel();
    watch?.cancel();
    watchDebounce?.cancel();
    scroll.dispose();
  }
}

class FilesApp extends StatefulWidget {
  const FilesApp({super.key, required this.window});
  final WinEntry window;

  @override
  State<FilesApp> createState() => _FilesAppState();
}

class _FilesAppState extends State<FilesApp> {
  final os = NeneOS.I;
  final List<_Tab> _tabs = [];
  int _cur = 0;
  final FocusNode _focus = FocusNode(debugLabel: 'files');
  final TextEditingController _pathCtl = TextEditingController();
  final TextEditingController _searchCtl = TextEditingController();
  bool _editingPath = false;
  String? _busy; // progress text of a running operation
  ({int size, int avail})? _disk;
  int _trashCount = 0;

  _Tab get t => _tabs[_cur];
  String get home => os.userHome;
  late final Trash trash = Trash(home);
  bool get inTrash => trash.contains(t.path);

  @override
  void initState() {
    super.initState();
    final args = widget.window.args;
    var start = args?['path'] as String? ?? home;
    if (FileSystemEntity.typeSync(start) == FileSystemEntityType.file) start = dirName(start);
    ensureUserFolders(home);
    _tabs.add(_Tab(start));
    _load(t);
    FileClipboard.I.addListener(_refreshUi);
    DiskService.I.addListener(_refreshUi);
    DiskService.I.attach();
    _refreshTrashCount();
  }

  @override
  void dispose() {
    FileClipboard.I.removeListener(_refreshUi);
    DiskService.I.removeListener(_refreshUi);
    DiskService.I.detach();
    for (final x in _tabs) {
      x.dispose();
    }
    _focus.dispose();
    _pathCtl.dispose();
    _searchCtl.dispose();
    super.dispose();
  }

  void _refreshUi() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshTrashCount() async {
    final n = await trash.count();
    if (mounted) setState(() => _trashCount = n);
  }

  void _setTitle() {
    widget.window.title = 'Files — ${inTrash ? 'Trash' : t.title}';
    os.wm.touch();
  }

  // ---------------------------------------------------------------- loading

  Future<void> _load(_Tab tab, {bool keepSelection = false}) async {
    tab.loading = true;
    tab.error = null;
    if (!keepSelection) {
      tab.selected.clear();
      tab.anchor = null;
    }
    if (mounted) setState(() {});
    try {
      final items = await FsOps.list(tab.path);
      tab.items = items;
      tab.selected.removeWhere((p) => !items.any((i) => i.path == p));
    } on FileSystemException catch (e) {
      tab.items = [];
      tab.error = e.osError?.message ?? e.message;
    }
    tab.loading = false;
    _watch(tab);
    if (tab == t) {
      _setTitle();
      FsOps.diskSpace(tab.path).then((d) {
        if (mounted) setState(() => _disk = d);
      });
    }
    if (mounted) setState(() {});
  }

  /// Refresh the tab when its folder changes on disk (inotify).
  void _watch(_Tab tab) {
    tab.watch?.cancel();
    tab.watch = null;
    try {
      tab.watch = Directory(tab.path).watch().listen((_) {
        tab.watchDebounce?.cancel();
        tab.watchDebounce = Timer(const Duration(milliseconds: 250), () {
          if (mounted) _load(tab, keepSelection: true);
          if (inTrash || tab == t) _refreshTrashCount();
        });
      }, onError: (_) {});
    } catch (_) {}
  }

  void _go(String path, {bool history = true, _Tab? tab}) {
    final x = tab ?? t;
    if (path == x.path) {
      _load(x, keepSelection: true);
      return;
    }
    if (FileSystemEntity.typeSync(path) != FileSystemEntityType.directory) {
      os.notify('Files', 'Folder not found: $path', icon: Icons.folder_off_outlined);
      return;
    }
    if (history) {
      x.back.add(x.path);
      x.fwd.clear();
    }
    x.path = path;
    _clearSearch(x);
    _editingPath = false;
    _load(x);
  }

  void _back() {
    if (t.back.isEmpty) return;
    t.fwd.add(t.path);
    _go(t.back.removeLast(), history: false);
  }

  void _forward() {
    if (t.fwd.isEmpty) return;
    t.back.add(t.path);
    _go(t.fwd.removeLast(), history: false);
  }

  void _up() {
    if (t.path != '/') _go(dirName(t.path));
  }

  // ---------------------------------------------------------------- tabs

  void _newTab([String? path]) {
    setState(() {
      _tabs.add(_Tab(path ?? home));
      _cur = _tabs.length - 1;
    });
    _load(t);
  }

  void _closeTab(int i) {
    if (_tabs.length == 1) {
      os.wm.close(widget.window);
      return;
    }
    setState(() {
      _tabs.removeAt(i).dispose();
      if (_cur >= _tabs.length) _cur = _tabs.length - 1;
      if (i < _cur) _cur--;
    });
    _setTitle();
  }

  void _switchTab(int i) {
    setState(() {
      _cur = i;
      _editingPath = false;
      _searchCtl.text = t.filter;
    });
    _setTitle();
    FsOps.diskSpace(t.path).then((d) {
      if (mounted) setState(() => _disk = d);
    });
  }

  // ---------------------------------------------------------------- view model

  List<FsItem> get _visible {
    final p = os.prefs;
    var list = t.searchResults ?? t.items;
    if (!p.filesShowHidden) list = list.where((i) => !i.hidden).toList();
    if (t.filter.isNotEmpty && t.searchResults == null) {
      final f = t.filter.toLowerCase();
      list = list.where((i) => i.name.toLowerCase().contains(f)).toList();
    }
    int cmp(FsItem a, FsItem b) {
      if (p.filesFoldersFirst && a.isDir != b.isDir) return a.isDir ? -1 : 1;
      final r = switch (p.filesSort) {
        'size' => a.size.compareTo(b.size),
        'modified' => a.modified.compareTo(b.modified),
        'type' => kindLabel(a).compareTo(kindLabel(b)),
        _ => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      };
      return p.filesSortDesc ? -r : r;
    }

    return List.of(list)..sort(cmp);
  }

  List<String> get _selection => t.selected.toList();

  void _select(FsItem i, List<FsItem> visible) {
    final kb = HardwareKeyboard.instance;
    setState(() {
      if (kb.isShiftPressed && t.anchor != null) {
        final a = visible.indexWhere((x) => x.path == t.anchor);
        final b = visible.indexOf(i);
        if (a >= 0 && b >= 0) {
          if (!kb.isControlPressed) t.selected.clear();
          for (var k = a < b ? a : b; k <= (a < b ? b : a); k++) {
            t.selected.add(visible[k].path);
          }
          return;
        }
      }
      if (kb.isControlPressed) {
        t.selected.contains(i.path) ? t.selected.remove(i.path) : t.selected.add(i.path);
      } else {
        t.selected
          ..clear()
          ..add(i.path);
      }
      t.anchor = i.path;
    });
    _focus.requestFocus();
  }

  // ---------------------------------------------------------------- actions

  void _open(FsItem i, {bool newTab = false}) {
    if (i.isDir) {
      newTab ? _newTab(i.path) : _go(i.path);
      return;
    }
    if (inTrash) {
      os.notify('Files', 'Restore "${i.name}" to open it.', icon: Icons.delete_outline);
      return;
    }
    if (!openFile(i.path)) _openWith(i.path);
  }

  Future<void> _openWith(String path) async {
    final handlers = handlersFor(path, all: true);
    var always = false;
    final ext = extOf(baseName(path));
    final r = await showDialog<String>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('Open "${baseName(path)}" with'),
          content: SizedBox(
            width: 380,
            height: 360,
            child: Column(
              children: [
                Expanded(
                  child: handlers.isEmpty
                      ? const Center(
                          child: Text(
                            'No application can open this file.\n'
                            'Turn on Linux Desktop Apps for more choices.',
                            textAlign: TextAlign.center,
                          ),
                        )
                      : ListView(
                          children: [
                            for (final h in handlers)
                              ListTile(
                                leading: h.linux != null
                                    ? LinuxIcon(app: h.linux, size: 32)
                                    : h.builtin != null
                                        ? BuiltinIcon(h.builtin!, size: 32)
                                        : const Icon(Icons.window_outlined, size: 32),
                                title: Text(h.name),
                                subtitle: Text(h.linux != null ? 'Linux app' : 'NeneOS app'),
                                trailing: os.prefs.openWith[ext] == h.id ? const Icon(Icons.check, size: 18) : null,
                                onTap: () => Navigator.pop(c, h.id),
                              ),
                          ],
                        ),
                ),
                if (ext.isNotEmpty)
                  CheckboxListTile(
                    value: always,
                    onChanged: (v) => set(() => always = v ?? false),
                    title: Text('Always use for .$ext files'),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: EdgeInsets.zero,
                  ),
              ],
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel'))],
        ),
      ),
    );
    if (r == null) return;
    if (always && ext.isNotEmpty) os.updatePrefs((p) => p.openWith = {...p.openWith, ext: r});
    openFile(path, handlerId: r);
  }

  Future<void> _run(String what, Future<void> Function(void Function(String) progress) job) async {
    setState(() => _busy = what);
    try {
      await job((n) {
        if (mounted) setState(() => _busy = '$what $n');
      });
    } on FileSystemException catch (e) {
      os.notify('Files', '${e.message}${e.path != null ? ' (${baseName(e.path!)})' : ''}', icon: Icons.error_outline);
    } catch (e) {
      os.notify('Files', '$e', icon: Icons.error_outline);
    }
    if (mounted) setState(() => _busy = null);
    _load(t, keepSelection: true);
    _refreshTrashCount();
  }

  void _copy({bool cut = false}) {
    if (t.selected.isEmpty) return;
    FileClipboard.I.set(_selection, cut: cut);
    os.notify(
      'Files',
      '${t.selected.length} item${t.selected.length == 1 ? '' : 's'} ${cut ? 'cut' : 'copied'}',
      icon: cut ? Icons.content_cut : Icons.content_copy,
    );
  }

  void _paste([String? into]) {
    final cb = FileClipboard.I;
    if (cb.isEmpty || inTrash) return;
    final dest = into ?? t.path;
    final paths = List.of(cb.paths);
    final cut = cb.cut;
    _run(cut ? 'Moving' : 'Copying', (pr) async {
      for (final p in paths) {
        cut ? await FsOps.move(p, dest, progress: pr) : await FsOps.copy(p, dest, progress: pr);
      }
      if (cut) cb.clear();
    });
  }

  Future<void> _drop(List<String> paths, String dest) async {
    if (paths.isEmpty || paths.contains(dest)) return;
    final copy = HardwareKeyboard.instance.isControlPressed;
    if (trash.contains(dest)) {
      _run('Moving to Trash', (pr) async {
        for (final p in paths) {
          pr(baseName(p));
          await trash.trash(p);
        }
      });
      return;
    }
    _run(copy ? 'Copying' : 'Moving', (pr) async {
      for (final p in paths) {
        copy ? await FsOps.copy(p, dest, progress: pr) : await FsOps.move(p, dest, progress: pr);
      }
    });
  }

  Future<void> _trash({bool permanent = false}) async {
    if (t.selected.isEmpty) return;
    final paths = _selection;
    final n = paths.length == 1 ? '"${baseName(paths.first)}"' : '${paths.length} items';
    if (permanent || inTrash) {
      final ok = await _confirm('Delete $n permanently?', 'This can’t be undone.', 'Delete');
      if (!ok) return;
      _run('Deleting', (pr) async {
        for (final p in paths) {
          pr(baseName(p));
          inTrash ? await trash.deleteForever(p) : await FsOps.deletePermanently(p);
        }
      });
      return;
    }
    if (os.prefs.filesConfirmTrash && !await _confirm('Move $n to the Trash?', '', 'Move to Trash')) return;
    _run('Moving to Trash', (pr) async {
      for (final p in paths) {
        pr(baseName(p));
        await trash.trash(p);
      }
    });
  }

  Future<void> _restore() async {
    final paths = _selection;
    _run('Restoring', (pr) async {
      for (final p in paths) {
        pr(baseName(p));
        await trash.restore(p);
      }
    });
  }

  Future<void> _emptyTrash() async {
    if (!await _confirm('Empty the Trash?', 'All items in the Trash will be deleted permanently.', 'Empty Trash')) {
      return;
    }
    _run('Emptying Trash', (_) => trash.empty());
  }

  Future<bool> _confirm(String title, String body, String ok) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: body.isEmpty ? null : Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
        ],
      ),
    );
    return r ?? false;
  }

  Future<String?> _askName(String title, String initial, {String ok = 'OK', bool selectStem = true}) {
    final ctl = TextEditingController(text: initial);
    final e = extOf(initial);
    ctl.selection = TextSelection(
      baseOffset: 0,
      extentOffset: selectStem && e.isNotEmpty ? initial.length - e.length - 1 : initial.length,
    );
    return showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 360,
          child: TextField(controller: ctl, autofocus: true, onSubmitted: (v) => Navigator.pop(c, v.trim())),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: Text(ok)),
        ],
      ),
    );
  }

  Future<void> _rename() async {
    if (t.selected.length != 1) return;
    final p = t.selected.first;
    final n = await _askName('Rename', baseName(p), ok: 'Rename');
    if (n == null || n.isEmpty || n == baseName(p)) return;
    try {
      final dst = await FsOps.rename(p, n);
      t.selected
        ..clear()
        ..add(dst);
      _load(t, keepSelection: true);
    } on FileSystemException catch (e) {
      os.notify('Files', e.message, icon: Icons.error_outline);
    }
  }

  Future<void> _newFolder() async {
    final n = await _askName('New folder', FsOps.uniqueName(t.path, 'New Folder'), ok: 'Create', selectStem: false);
    if (n == null || n.isEmpty) return;
    try {
      final p = joinPath(t.path, n);
      await Directory(p).create();
      t.selected
        ..clear()
        ..add(p);
      _load(t, keepSelection: true);
    } on FileSystemException catch (e) {
      os.notify('Files', e.osError?.message ?? e.message, icon: Icons.error_outline);
    }
  }

  Future<void> _newFile() async {
    final n = await _askName('New text file', FsOps.uniqueName(t.path, 'New File.txt'), ok: 'Create');
    if (n == null || n.isEmpty) return;
    try {
      final p = joinPath(t.path, n);
      if (await File(p).exists()) throw const FileSystemException('A file with that name already exists');
      await File(p).create();
      t.selected
        ..clear()
        ..add(p);
      _load(t, keepSelection: true);
    } on FileSystemException catch (e) {
      os.notify('Files', e.osError?.message ?? e.message, icon: Icons.error_outline);
    }
  }

  Future<void> _duplicate() async {
    final paths = _selection;
    _run('Duplicating', (pr) async {
      for (final p in paths) {
        await FsOps.copy(p, dirName(p), progress: pr);
      }
    });
  }

  Future<void> _compress() async {
    final paths = _selection;
    if (paths.isEmpty) return;
    final base = paths.length == 1 ? baseName(paths.first) : 'Archive';
    final n = await _askName('Compress', FsOps.uniqueName(t.path, '$base.tar.gz'), ok: 'Create', selectStem: false);
    if (n == null || n.isEmpty) return;
    _run('Compressing', (_) async {
      final r = await FsOps.compress(paths, joinPath(t.path, n));
      if (r.exitCode != 0) throw '${r.stderr}'.trim();
    });
  }

  void _extract(String p) {
    _run('Extracting', (_) async {
      final r = await FsOps.extract(p);
      if (r.exitCode != 0) throw '${r.stderr}'.trim();
    });
  }

  void _copyPath() {
    final s = t.selected.isEmpty ? t.path : _selection.join('\n');
    Clipboard.setData(ClipboardData(text: s));
    os.notify('Files', 'Path copied', icon: Icons.link);
  }

  void _openTerminal(String dir) => os.openApp('terminal', args: {'cwd': dir});

  void _toggleBookmark(String p) {
    os.updatePrefs((pr) {
      final b = List.of(pr.fileBookmarks);
      b.contains(p) ? b.remove(p) : b.add(p);
      pr.fileBookmarks = b;
    });
  }

  void _selectAll() => setState(
    () => t.selected
      ..clear()
      ..addAll(_visible.map((i) => i.path)),
  );

  // ---------------------------------------------------------------- search

  void _onSearch(String q) {
    t.filter = q;
    if (t.deepSearch) {
      _startDeepSearch();
    } else {
      setState(() {});
    }
  }

  void _clearSearch(_Tab x) {
    x.searchSub?.cancel();
    x.searchSub = null;
    x.searchResults = null;
    x.filter = '';
    if (x == t) _searchCtl.clear();
  }

  void _startDeepSearch() {
    final tab = t;
    tab.searchSub?.cancel();
    if (tab.filter.isEmpty) {
      setState(() => tab.searchResults = null);
      return;
    }
    final q = tab.filter.toLowerCase();
    final results = <FsItem>[];
    setState(() => tab.searchResults = results);
    var pending = 0;
    tab.searchSub = Directory(tab.path).list(recursive: true, followLinks: false).handleError((_) {}).listen((e) {
      if (!baseName(e.path).toLowerCase().contains(q)) return;
      if (!os.prefs.filesShowHidden && e.path.substring(tab.path.length).contains('/.')) return;
      if (results.length >= 2000) {
        tab.searchSub?.cancel();
        return;
      }
      pending++;
      e.stat().then((st) {
        results.add(FsItem(e.path, st));
        if (--pending == 0 && mounted && tab == t) setState(() {});
      });
    });
  }

  // ---------------------------------------------------------------- menus

  Future<void> _itemMenu(FsItem i, Offset at) async {
    if (!t.selected.contains(i.path)) {
      setState(() {
        t.selected
          ..clear()
          ..add(i.path);
        t.anchor = i.path;
      });
    }
    final many = t.selected.length > 1;
    PopupMenuEntry<String> item(String v, IconData icon, String label, {String? key, bool enabled = true}) =>
        PopupMenuItem<String>(
          value: v,
          enabled: enabled,
          height: 38,
          child: Row(
            children: [
              Icon(icon, size: 18),
              const SizedBox(width: 12),
              Expanded(child: Text(label)),
              if (key != null) Text(key, style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
            ],
          ),
        );
    final items = <PopupMenuEntry<String>>[
      if (inTrash) ...[
        item('restore', Icons.restore_from_trash_outlined, 'Restore'),
        item('forever', Icons.delete_forever_outlined, 'Delete permanently', key: 'Del'),
      ] else ...[
        item('open', i.isDir ? Icons.folder_open_outlined : Icons.open_in_new, 'Open', key: 'Enter'),
        if (i.isDir) item('tab', Icons.tab_outlined, 'Open in new tab'),
        if (!i.isDir) item('openwith', Icons.apps_outlined, 'Open with…'),
        if (i.isDir) item('term', Icons.terminal, 'Open in Terminal'),
        if (!many && !i.isDir && isViewableImage(i.name)) item('wallpaper', Icons.wallpaper, 'Set as wallpaper'),
        const PopupMenuDivider(),
        item('cut', Icons.content_cut, 'Cut', key: 'Ctrl+X'),
        item('copy', Icons.content_copy, 'Copy', key: 'Ctrl+C'),
        if (i.isDir) item('pasteinto', Icons.content_paste, 'Paste into folder', enabled: !FileClipboard.I.isEmpty),
        item('dup', Icons.control_point_duplicate, 'Duplicate'),
        item('rename', Icons.drive_file_rename_outline, 'Rename', key: 'F2', enabled: !many),
        item('copypath', Icons.link, 'Copy path'),
        const PopupMenuDivider(),
        item('compress', Icons.archive_outlined, 'Compress…'),
        if (!many && FsOps.canExtract(i.name)) item('extract', Icons.unarchive_outlined, 'Extract here'),
        if (i.isDir && !many)
          item(
            'bookmark',
            Icons.bookmark_border,
            os.prefs.fileBookmarks.contains(i.path) ? 'Remove bookmark' : 'Add to bookmarks',
          ),
        const PopupMenuDivider(),
        item('trash', Icons.delete_outline, 'Move to Trash', key: 'Del'),
        item('forever', Icons.delete_forever_outlined, 'Delete permanently', key: 'Shift+Del'),
      ],
      const PopupMenuDivider(),
      item('props', Icons.info_outline, 'Properties', key: 'Alt+Enter'),
    ];
    final r = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: items,
    );
    switch (r) {
      case 'open':
        _open(i);
      case 'tab':
        _newTab(i.path);
      case 'openwith':
        _openWith(i.path);
      case 'term':
        _openTerminal(i.path);
      case 'wallpaper':
        setWallpaperFrom(i.path);
      case 'cut':
        _copy(cut: true);
      case 'copy':
        _copy();
      case 'pasteinto':
        _paste(i.path);
      case 'dup':
        _duplicate();
      case 'rename':
        _rename();
      case 'copypath':
        _copyPath();
      case 'compress':
        _compress();
      case 'extract':
        _extract(i.path);
      case 'bookmark':
        _toggleBookmark(i.path);
      case 'trash':
        _trash();
      case 'forever':
        _trash(permanent: true);
      case 'restore':
        _restore();
      case 'props':
        _properties(_selection);
    }
  }

  Future<void> _backgroundMenu(Offset at) async {
    setState(() => t.selected.clear());
    final p = os.prefs;
    PopupMenuEntry<String> item(String v, IconData icon, String label, {bool enabled = true, bool? check}) =>
        PopupMenuItem<String>(
          value: v,
          enabled: enabled,
          height: 38,
          child: Row(
            children: [
              Icon(icon, size: 18),
              const SizedBox(width: 12),
              Expanded(child: Text(label)),
              if (check == true) const Icon(Icons.check, size: 16),
            ],
          ),
        );
    final r = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        if (inTrash)
          item('empty', Icons.delete_sweep_outlined, 'Empty Trash', enabled: t.items.isNotEmpty)
        else ...[
          item('newfolder', Icons.create_new_folder_outlined, 'New folder'),
          item('newfile', Icons.note_add_outlined, 'New text file'),
          item('paste', Icons.content_paste, 'Paste', enabled: !FileClipboard.I.isEmpty),
          const PopupMenuDivider(),
          item('term', Icons.terminal, 'Open in Terminal'),
        ],
        item('selectall', Icons.select_all, 'Select all'),
        const PopupMenuDivider(),
        item('sort:name', Icons.sort_by_alpha, 'Sort by name', check: p.filesSort == 'name'),
        item('sort:modified', Icons.schedule, 'Sort by date modified', check: p.filesSort == 'modified'),
        item('sort:size', Icons.straighten, 'Sort by size', check: p.filesSort == 'size'),
        item('sort:type', Icons.category_outlined, 'Sort by type', check: p.filesSort == 'type'),
        item('desc', Icons.swap_vert, 'Descending', check: p.filesSortDesc),
        const PopupMenuDivider(),
        item('hidden', Icons.visibility_outlined, 'Show hidden files', check: p.filesShowHidden),
        item('refresh', Icons.refresh, 'Refresh'),
        item('props', Icons.info_outline, 'Properties'),
      ],
    );
    if (r == null) return;
    if (r.startsWith('sort:')) {
      os.updatePrefs((p) => p.filesSort = r.substring(5));
      return;
    }
    switch (r) {
      case 'newfolder':
        _newFolder();
      case 'newfile':
        _newFile();
      case 'paste':
        _paste();
      case 'term':
        _openTerminal(t.path);
      case 'selectall':
        _selectAll();
      case 'desc':
        os.updatePrefs((p) => p.filesSortDesc = !p.filesSortDesc);
      case 'hidden':
        os.updatePrefs((p) => p.filesShowHidden = !p.filesShowHidden);
      case 'refresh':
        _load(t, keepSelection: true);
      case 'empty':
        _emptyTrash();
      case 'props':
        _properties([t.path]);
    }
  }

  void _properties(List<String> paths) {
    if (paths.isEmpty) return;
    showDialog<void>(
      context: context,
      builder: (_) => _PropertiesDialog(paths: paths, trash: trash),
    );
  }

  // ---------------------------------------------------------------- keyboard

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed, alt = kb.isAltPressed, shift = kb.isShiftPressed;
    final k = e.logicalKey;
    final vis = _visible;

    void moveSel(int delta) {
      if (vis.isEmpty) return;
      var idx = t.anchor == null ? -1 : vis.indexWhere((i) => i.path == t.anchor);
      idx = (idx + delta).clamp(0, vis.length - 1);
      setState(() {
        if (!shift) t.selected.clear();
        t.selected.add(vis[idx].path);
        t.anchor = vis[idx].path;
      });
    }

    final cols = os.prefs.filesGridView ? _gridCols : 1;
    if (ctrl && k == LogicalKeyboardKey.keyT) {
      _newTab(t.path);
    } else if (ctrl && k == LogicalKeyboardKey.keyW) {
      _closeTab(_cur);
    } else if (ctrl && k == LogicalKeyboardKey.tab) {
      _switchTab((_cur + (shift ? -1 : 1)) % _tabs.length);
    } else if (ctrl && k == LogicalKeyboardKey.keyL) {
      setState(() {
        _editingPath = true;
        _pathCtl.text = t.path;
      });
    } else if (ctrl && k == LogicalKeyboardKey.keyF) {
      _searchFocus.requestFocus();
    } else if (ctrl && k == LogicalKeyboardKey.keyA) {
      _selectAll();
    } else if (ctrl && k == LogicalKeyboardKey.keyC) {
      _copy();
    } else if (ctrl && k == LogicalKeyboardKey.keyX) {
      _copy(cut: true);
    } else if (ctrl && k == LogicalKeyboardKey.keyV) {
      _paste();
    } else if (ctrl && k == LogicalKeyboardKey.keyH) {
      os.updatePrefs((p) => p.filesShowHidden = !p.filesShowHidden);
    } else if (ctrl && k == LogicalKeyboardKey.keyD) {
      _toggleBookmark(t.path);
    } else if (ctrl && shift && k == LogicalKeyboardKey.keyN) {
      _newFolder();
    } else if (ctrl && k == LogicalKeyboardKey.digit1) {
      os.updatePrefs((p) => p.filesGridView = false);
    } else if (ctrl && k == LogicalKeyboardKey.digit2) {
      os.updatePrefs((p) => p.filesGridView = true);
    } else if (alt && k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.backspace) {
      _back();
    } else if (alt && k == LogicalKeyboardKey.arrowRight) {
      _forward();
    } else if (alt && k == LogicalKeyboardKey.arrowUp) {
      _up();
    } else if (alt && k == LogicalKeyboardKey.enter) {
      _properties(t.selected.isEmpty ? [t.path] : _selection);
    } else if (k == LogicalKeyboardKey.f2) {
      _rename();
    } else if (k == LogicalKeyboardKey.f5) {
      _load(t, keepSelection: true);
    } else if (k == LogicalKeyboardKey.delete) {
      _trash(permanent: shift);
    } else if (k == LogicalKeyboardKey.enter) {
      final sel = vis.where((i) => t.selected.contains(i.path)).toList();
      if (sel.length == 1) _open(sel.first);
    } else if (k == LogicalKeyboardKey.arrowDown) {
      moveSel(cols);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      moveSel(-cols);
    } else if (k == LogicalKeyboardKey.arrowRight && cols > 1) {
      moveSel(1);
    } else if (k == LogicalKeyboardKey.arrowLeft && cols > 1) {
      moveSel(-1);
    } else if (k == LogicalKeyboardKey.escape) {
      if (t.selected.isEmpty) return KeyEventResult.ignored;
      setState(() => t.selected.clear());
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  final FocusNode _searchFocus = FocusNode(debugLabel: 'files-search');
  int _gridCols = 1;

  // ---------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Column(
        children: [
          _tabBar(scheme),
          _toolbar(scheme),
          Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.5)),
          Expanded(
            child: Row(
              children: [
                if (widget.window.rect.width >= 620) ...[
                  SizedBox(width: 200, child: _sidebar(scheme)),
                  VerticalDivider(width: 1, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                ],
                Expanded(child: _content(scheme)),
              ],
            ),
          ),
          _statusBar(scheme),
        ],
      ),
    );
  }

  Widget _tabBar(ColorScheme scheme) {
    return Container(
      height: 38,
      padding: const EdgeInsets.only(left: 6, top: 4, right: 6),
      color: scheme.surfaceContainerLow,
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (var i = 0; i < _tabs.length; i++)
                  DragTarget<List<String>>(
                    onWillAcceptWithDetails: (_) => true,
                    onAcceptWithDetails: (d) => _drop(d.data, _tabs[i].path),
                    builder: (context, cand, _) => _TabChip(
                      title: trash.contains(_tabs[i].path) ? 'Trash' : _tabs[i].title,
                      icon: trash.contains(_tabs[i].path) ? Icons.delete_outline : Icons.folder_outlined,
                      active: i == _cur,
                      highlight: cand.isNotEmpty,
                      onTap: () => _switchTab(i),
                      onClose: () => _closeTab(i),
                    ),
                  ),
                IconButton(
                  tooltip: 'New tab (Ctrl+T)',
                  iconSize: 18,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _newTab(t.path),
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _toolbar(ColorScheme scheme) {
    final p = os.prefs;
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      child: Row(
        children: [
          _tb(Icons.arrow_back, 'Back (Alt+←)', t.back.isEmpty ? null : _back),
          _tb(Icons.arrow_forward, 'Forward (Alt+→)', t.fwd.isEmpty ? null : _forward),
          _tb(Icons.arrow_upward, 'Up (Alt+↑)', t.path == '/' ? null : _up),
          _tb(Icons.refresh, 'Refresh (F5)', () => _load(t, keepSelection: true)),
          const SizedBox(width: 6),
          Expanded(child: _pathBar(scheme)),
          const SizedBox(width: 8),
          SizedBox(
            width: 200,
            height: 34,
            child: TextField(
              controller: _searchCtl,
              focusNode: _searchFocus,
              onChanged: _onSearch,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                hintText: t.deepSearch ? 'Search subfolders' : 'Filter this folder',
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: IconButton(
                  tooltip: t.deepSearch ? 'Searching subfolders' : 'Search subfolders too',
                  iconSize: 16,
                  isSelected: t.deepSearch,
                  icon: Icon(t.deepSearch ? Icons.account_tree : Icons.account_tree_outlined),
                  onPressed: () {
                    setState(() => t.deepSearch = !t.deepSearch);
                    t.deepSearch ? _startDeepSearch() : setState(() => t.searchSub?.cancel());
                    if (!t.deepSearch) setState(() => t.searchResults = null);
                  },
                ),
                filled: true,
                fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
              ),
            ),
          ),
          const SizedBox(width: 4),
          _tb(
            p.filesGridView ? Icons.view_list_outlined : Icons.grid_view_outlined,
            p.filesGridView ? 'List view (Ctrl+1)' : 'Grid view (Ctrl+2)',
            () => os.updatePrefs((p) => p.filesGridView = !p.filesGridView),
          ),
          _tb(Icons.create_new_folder_outlined, 'New folder (Ctrl+Shift+N)', inTrash ? null : _newFolder),
          PopupMenuButton<String>(
            tooltip: 'More',
            icon: const Icon(Icons.more_vert, size: 20),
            onSelected: (v) {
              switch (v) {
                case 'hidden':
                  os.updatePrefs((p) => p.filesShowHidden = !p.filesShowHidden);
                case 'folders':
                  os.updatePrefs((p) => p.filesFoldersFirst = !p.filesFoldersFirst);
                case 'single':
                  os.updatePrefs((p) => p.filesSingleClick = !p.filesSingleClick);
                case 'confirm':
                  os.updatePrefs((p) => p.filesConfirmTrash = !p.filesConfirmTrash);
                case 'bookmark':
                  _toggleBookmark(t.path);
                case 'term':
                  _openTerminal(t.path);
                case 'newfile':
                  _newFile();
                case 'resetopen':
                  os.updatePrefs((p) => p.openWith = {});
                  os.notify('Files', 'Default applications reset', icon: Icons.restart_alt);
              }
            },
            itemBuilder: (_) => [
              _check('hidden', 'Show hidden files', p.filesShowHidden),
              _check('folders', 'Folders before files', p.filesFoldersFirst),
              _check('single', 'Open items with a single click', p.filesSingleClick),
              _check('confirm', 'Ask before moving to Trash', p.filesConfirmTrash),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'bookmark',
                child: Text(p.fileBookmarks.contains(t.path) ? 'Remove bookmark' : 'Bookmark this folder (Ctrl+D)'),
              ),
              const PopupMenuItem(value: 'newfile', child: Text('New text file')),
              const PopupMenuItem(value: 'term', child: Text('Open in Terminal')),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'resetopen',
                enabled: p.openWith.isNotEmpty,
                child: Text('Reset default apps (${p.openWith.length})'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  PopupMenuItem<String> _check(String v, String label, bool on) => PopupMenuItem(
    value: v,
    child: Row(
      children: [
        Icon(on ? Icons.check_box : Icons.check_box_outline_blank, size: 18),
        const SizedBox(width: 10),
        Text(label),
      ],
    ),
  );

  Widget _tb(IconData icon, String tip, VoidCallback? onTap) =>
      IconButton(tooltip: tip, iconSize: 20, visualDensity: VisualDensity.compact, onPressed: onTap, icon: Icon(icon));

  Widget _pathBar(ColorScheme scheme) {
    final deco = BoxDecoration(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
      borderRadius: BorderRadius.circular(10),
    );
    if (_editingPath) {
      return Container(
        height: 34,
        decoration: deco,
        child: TextField(
          controller: _pathCtl,
          autofocus: true,
          style: const TextStyle(fontSize: 13),
          decoration: const InputDecoration(
            isDense: true,
            border: InputBorder.none,
            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          ),
          onSubmitted: (v) {
            var p = v.trim();
            if (p.startsWith('~')) p = home + p.substring(1);
            if (p.length > 1 && p.endsWith('/')) p = p.substring(0, p.length - 1);
            setState(() => _editingPath = false);
            if (p.isNotEmpty) _go(p);
            _focus.requestFocus();
          },
          onTapOutside: (_) => setState(() => _editingPath = false),
        ),
      );
    }
    // breadcrumbs, with the home folder shown as "Home"
    final crumbs = <(String, String)>[];
    if (inTrash) {
      crumbs.add(('Trash', trash.files));
    } else if (t.path == home || t.path.startsWith('$home/')) {
      crumbs.add(('Home', home));
      var acc = home;
      for (final s in t.path.substring(home.length).split('/').where((s) => s.isNotEmpty)) {
        acc = '$acc/$s';
        crumbs.add((s, acc));
      }
    } else {
      crumbs.add(('File System', '/'));
      var acc = '';
      for (final s in t.path.split('/').where((s) => s.isNotEmpty)) {
        acc = '$acc/$s';
        crumbs.add((s, acc));
      }
    }
    return GestureDetector(
      onTap: () => setState(() {
        _editingPath = true;
        _pathCtl.text = t.path;
      }),
      child: Container(
        height: 34,
        decoration: deco,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: LayoutBuilder(
          builder: (context, c) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            reverse: true,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: c.maxWidth),
              child: Row(
                children: [
                  for (var i = 0; i < crumbs.length; i++) ...[
                    if (i > 0) Icon(Icons.chevron_right, size: 16, color: scheme.onSurfaceVariant),
                    DragTarget<List<String>>(
                      onWillAcceptWithDetails: (_) => true,
                      onAcceptWithDetails: (d) => _drop(d.data, crumbs[i].$2),
                      builder: (context, cand, _) => InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () => _go(crumbs[i].$2),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: cand.isNotEmpty ? scheme.primary.withValues(alpha: 0.2) : null,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            crumbs[i].$1,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: i == crumbs.length - 1 ? FontWeight.w600 : FontWeight.normal,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 40),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openVolume(Volume v, {bool newTab = false}) async {
    try {
      final mp = await DiskService.I.mount(v);
      if (!mounted) return;
      newTab ? _newTab(mp) : _go(mp);
    } catch (e) {
      os.notify('Files', '$e', icon: Icons.error_outline);
    }
  }

  Future<void> _ejectVolume(Volume v) async {
    final mp = v.mountpoint;
    try {
      await DiskService.I.eject(v);
      if (!mounted) return;
      // leave folders on the ejected disk
      if (mp != null) {
        for (final tab in _tabs) {
          if (tab.path == mp || tab.path.startsWith('$mp/')) _go(home, tab: tab);
        }
      }
      if (v.external) os.notify('Files', '${v.label} can be removed safely.', icon: Icons.eject);
    } catch (e) {
      os.notify('Files', '$e', icon: Icons.error_outline);
    }
  }

  Widget _volumeTile(ColorScheme scheme, Volume v) {
    final mp = v.mountpoint;
    final active = mp != null && (t.path == mp || t.path.startsWith('$mp/'));
    final busy = DiskService.I.busy.contains(v.device);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Material(
        color: active ? scheme.primary.withValues(alpha: 0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: busy ? null : () => _openVolume(v),
          onSecondaryTapDown: (d) async {
            final r = await showMenu<String>(
              context: context,
              position: RelativeRect.fromLTRB(d.globalPosition.dx, d.globalPosition.dy, d.globalPosition.dx, d.globalPosition.dy),
              items: [
                const PopupMenuItem(value: 'open', child: Text('Open')),
                const PopupMenuItem(value: 'tab', child: Text('Open in new tab')),
                if (mp != null || v.external)
                  PopupMenuItem(value: 'eject', child: Text(v.external ? 'Eject' : 'Unmount')),
              ],
            );
            if (r == 'open') _openVolume(v);
            if (r == 'tab') _openVolume(v, newTab: true);
            if (r == 'eject') _ejectVolume(v);
          },
          child: Tooltip(
            message: '${v.device} · ${v.fstype} · ${v.sizeText}${v.readOnly ? ' · read-only' : ''}${mp != null ? '\n$mp' : ''}',
            waitDuration: const Duration(milliseconds: 600),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 3, 2, 3),
              child: Row(children: [
                Icon(v.icon, size: 18, color: active ? scheme.primary : scheme.onSurfaceVariant),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(v.label,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: active ? FontWeight.w600 : null)),
                    Text(v.sizeText, style: TextStyle(fontSize: 10.5, color: scheme.onSurfaceVariant)),
                  ]),
                ),
                if (busy)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                else if (mp != null || (v.external && !v.optical))
                  IconButton(
                    tooltip: v.external ? 'Eject' : 'Unmount',
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    onPressed: () => _ejectVolume(v),
                    icon: Icon(Icons.eject, color: scheme.onSurfaceVariant),
                  )
                else
                  const SizedBox(height: 32),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sidebar(ColorScheme scheme) {
    Widget place(String label, IconData icon, String path, {Widget? trailing, Color? color}) {
      final active = t.path == path;
      return DragTarget<List<String>>(
        onWillAcceptWithDetails: (_) => true,
        onAcceptWithDetails: (d) => _drop(d.data, path),
        builder: (context, cand, _) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
          child: Material(
            color: cand.isNotEmpty
                ? scheme.primary.withValues(alpha: 0.25)
                : active
                ? scheme.primary.withValues(alpha: 0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                if (path == trash.files) Directory(path).createSync(recursive: true);
                _go(path);
              },
              onSecondaryTapDown: (d) async {
                final r = await showMenu<String>(
                  context: context,
                  position: RelativeRect.fromLTRB(
                    d.globalPosition.dx,
                    d.globalPosition.dy,
                    d.globalPosition.dx,
                    d.globalPosition.dy,
                  ),
                  items: [
                    const PopupMenuItem(value: 'tab', child: Text('Open in new tab')),
                    if (path == trash.files) const PopupMenuItem(value: 'empty', child: Text('Empty Trash')),
                    if (os.prefs.fileBookmarks.contains(path))
                      const PopupMenuItem(value: 'unbookmark', child: Text('Remove bookmark')),
                  ],
                );
                if (r == 'tab') _newTab(path);
                if (r == 'empty') _emptyTrash();
                if (r == 'unbookmark') _toggleBookmark(path);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                child: Row(
                  children: [
                    Icon(icon, size: 18, color: color ?? (active ? scheme.primary : scheme.onSurfaceVariant)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        label,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: active ? FontWeight.w600 : null),
                      ),
                    ),
                    ?trailing,
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget header(String s) => Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 8, 4),
      child: Text(
        s,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: scheme.onSurfaceVariant, letterSpacing: .4),
      ),
    );

    final bookmarks = os.prefs.fileBookmarks.where((b) => Directory(b).existsSync()).toList();
    return Container(
      color: scheme.surfaceContainerLow.withValues(alpha: 0.5),
      child: ListView(
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          header('PLACES'),
          place('Home', Icons.home_outlined, home),
          for (final (name, icon) in userFolders) place(name, icon, joinPath(home, name)),
          place(
            'Trash',
            _trashCount > 0 ? Icons.delete : Icons.delete_outline,
            trash.files,
            trailing: _trashCount > 0
                ? Text('$_trashCount', style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant))
                : null,
          ),
          if (bookmarks.isNotEmpty) ...[
            header('BOOKMARKS'),
            for (final b in bookmarks) place(baseName(b), Icons.bookmark_outline, b),
          ],
          header('DEVICES'),
          place('File System', Icons.computer_outlined, '/'),
          for (final v in DiskService.I.volumes) _volumeTile(scheme, v),
          place('Temporary files', Icons.hourglass_empty, Directory.systemTemp.path),
        ],
      ),
    );
  }

  Widget _content(ColorScheme scheme) {
    if (t.loading && t.items.isEmpty) return const Center(child: CircularProgressIndicator());
    if (t.error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.block, size: 48, color: scheme.error),
            const SizedBox(height: 10),
            Text('Can’t open this folder', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(t.error!, style: TextStyle(color: scheme.onSurfaceVariant)),
          ],
        ),
      );
    }
    final vis = _visible;
    Widget body;
    if (vis.isEmpty) {
      body = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              inTrash ? Icons.delete_outline : (t.filter.isNotEmpty ? Icons.search_off : Icons.folder_open),
              size: 56,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 10),
            Text(
              inTrash
                  ? 'Trash is empty'
                  : t.filter.isNotEmpty
                  ? (t.searchSub != null && t.deepSearch ? 'Searching…' : 'No matches')
                  : 'This folder is empty',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      );
    } else if (os.prefs.filesGridView) {
      body = LayoutBuilder(
        builder: (context, c) {
          _gridCols = (c.maxWidth / 112).floor().clamp(1, 40);
          return GridView.builder(
            controller: t.scroll,
            padding: const EdgeInsets.all(10),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 112,
              mainAxisExtent: 116,
              crossAxisSpacing: 4,
              mainAxisSpacing: 4,
            ),
            itemCount: vis.length,
            itemBuilder: (_, i) => _itemWrap(vis[i], vis, grid: true, scheme: scheme),
          );
        },
      );
    } else {
      body = Column(
        children: [
          _listHeader(scheme),
          Expanded(
            child: ListView.builder(
              controller: t.scroll,
              itemExtent: 34,
              itemCount: vis.length,
              itemBuilder: (_, i) => _itemWrap(vis[i], vis, grid: false, scheme: scheme),
            ),
          ),
        ],
      );
    }
    return Column(
      children: [
        if (inTrash)
          Container(
            color: scheme.surfaceContainerHigh,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Row(
              children: [
                Icon(Icons.delete_outline, size: 18, color: scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                const Expanded(child: Text('Trash — items can be restored to where they came from')),
                TextButton(onPressed: t.selected.isEmpty ? null : _restore, child: const Text('Restore')),
                TextButton(onPressed: t.items.isEmpty ? null : _emptyTrash, child: const Text('Empty Trash')),
              ],
            ),
          ),
        if (t.searchResults != null)
          Container(
            color: scheme.surfaceContainerHigh,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Row(
              children: [
                const Icon(Icons.manage_search, size: 18),
                const SizedBox(width: 8),
                Expanded(child: Text('${vis.length} results for “${t.filter}” in ${t.title} and subfolders')),
              ],
            ),
          ),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () {
              setState(() => t.selected.clear());
              _focus.requestFocus();
            },
            onSecondaryTapDown: (d) => _backgroundMenu(d.globalPosition),
            child: DragTarget<List<String>>(
              onWillAcceptWithDetails: (d) => !d.data.every((p) => dirName(p) == t.path),
              onAcceptWithDetails: (d) => _drop(d.data, t.path),
              builder: (_, _, _) => body,
            ),
          ),
        ),
      ],
    );
  }

  Widget _listHeader(ColorScheme scheme) {
    final p = os.prefs;
    Widget col(String label, String key, {int flex = 0, double? width, TextAlign align = TextAlign.left}) {
      final active = p.filesSort == key;
      final child = InkWell(
        onTap: () => os.updatePrefs((pr) {
          if (pr.filesSort == key) {
            pr.filesSortDesc = !pr.filesSortDesc;
          } else {
            pr.filesSort = key;
            pr.filesSortDesc = false;
          }
        }),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisAlignment: align == TextAlign.right ? MainAxisAlignment.end : MainAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (active) Icon(p.filesSortDesc ? Icons.arrow_drop_down : Icons.arrow_drop_up, size: 16),
            ],
          ),
        ),
      );
      return flex > 0 ? Expanded(flex: flex, child: child) : SizedBox(width: width, child: child);
    }

    return Container(
      padding: const EdgeInsets.only(left: 36, right: 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4))),
      ),
      child: Row(
        children: [
          col('Name', 'name', flex: 5),
          col('Size', 'size', width: 90, align: TextAlign.right),
          col('Type', 'type', width: 130),
          col('Modified', 'modified', width: 150),
        ],
      ),
    );
  }

  Widget _itemWrap(FsItem i, List<FsItem> vis, {required bool grid, required ColorScheme scheme}) {
    final sel = t.selected.contains(i.path);
    final cut = FileClipboard.I.cut && FileClipboard.I.paths.contains(i.path);
    final tile = grid ? _gridTile(i, sel, scheme) : _listRow(i, sel, scheme);
    final dragPaths = sel ? _selection : [i.path];
    Widget w = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) {
        if (!sel || HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isShiftPressed) {
          _select(i, vis);
        }
      },
      onTap: () {
        if (sel && !HardwareKeyboard.instance.isControlPressed && !HardwareKeyboard.instance.isShiftPressed) {
          setState(() {
            t.selected
              ..clear()
              ..add(i.path);
            t.anchor = i.path;
          });
        }
        if (os.prefs.filesSingleClick && !HardwareKeyboard.instance.isControlPressed) _open(i);
      },
      onDoubleTap: os.prefs.filesSingleClick ? null : () => _open(i),
      onSecondaryTapDown: (d) => _itemMenu(i, d.globalPosition),
      onTertiaryTapUp: (_) => i.isDir ? _newTab(i.path) : null,
      child: Opacity(opacity: cut ? 0.5 : 1, child: tile),
    );
    w = Draggable<List<String>>(
      data: dragPaths,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: Material(
        color: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(10),
            boxShadow: const [BoxShadow(blurRadius: 12, color: Colors.black38)],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(kindIcon(i.kind), size: 18, color: kindColor(i.kind)),
              const SizedBox(width: 8),
              Text(
                dragPaths.length == 1 ? i.name : '${dragPaths.length} items',
                style: TextStyle(color: scheme.onPrimaryContainer, fontSize: 13),
              ),
            ],
          ),
        ),
      ),
      child: w,
    );
    if (i.isDir && !inTrash) {
      final inner = w; // capture now: the builder runs after `w` is reassigned
      w = DragTarget<List<String>>(
        onWillAcceptWithDetails: (d) => !d.data.contains(i.path),
        onAcceptWithDetails: (d) => _drop(d.data, i.path),
        builder: (context, cand, _) => Container(
          decoration: cand.isEmpty
              ? null
              : BoxDecoration(
                  border: Border.all(color: scheme.primary, width: 2),
                  borderRadius: BorderRadius.circular(8),
                ),
          child: inner,
        ),
      );
    }
    return w;
  }

  Widget _icon(FsItem i, double size) {
    if (i.kind == FileKind.image && isViewableImage(i.name) && size > 30 && i.size < 30 * 1024 * 1024) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Image.file(
          File(i.path),
          width: size,
          height: size,
          fit: BoxFit.cover,
          cacheWidth: (size * 2).round(),
          errorBuilder: (_, _, _) => Icon(kindIcon(i.kind), size: size, color: kindColor(i.kind)),
        ),
      );
    }
    var base = Icon(kindIcon(i.kind), size: size, color: kindColor(i.kind)) as Widget;
    if (i.kind == FileKind.windows && size > 18) {
      // the program's own icon, taken from the .exe (cached)
      final fallback = base;
      base = FutureBuilder<String?>(
        future: WineService.I.iconFor(i.path),
        builder: (_, snap) => snap.data == null
            ? fallback
            : Image.file(File(snap.data!), width: size, height: size, fit: BoxFit.contain,
                filterQuality: FilterQuality.medium, errorBuilder: (_, _, _) => fallback),
      );
    }
    if (!i.isLink) return base;
    return Stack(
      children: [
        base,
        Positioned(
          right: 0,
          bottom: 0,
          child: Icon(Icons.shortcut, size: size * 0.4, color: Colors.white70),
        ),
      ],
    );
  }

  Widget _listRow(FsItem i, bool sel, ColorScheme scheme) {
    final sub = TextStyle(fontSize: 12, color: scheme.onSurfaceVariant);
    final inSearch = t.searchResults != null;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: sel ? scheme.primary.withValues(alpha: 0.18) : null,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        children: [
          _icon(i, 20),
          const SizedBox(width: 10),
          Expanded(
            flex: 5,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: i.name),
                  if (inSearch) TextSpan(text: '  ${dirName(i.path).replaceFirst(t.path, '.')}', style: sub),
                ],
              ),
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
          SizedBox(
            width: 90,
            child: Text(i.isDir ? '' : formatSize(i.size), textAlign: TextAlign.right, style: sub),
          ),
          const SizedBox(width: 16),
          SizedBox(
            width: 122,
            child: Text(kindLabel(i), overflow: TextOverflow.ellipsis, style: sub),
          ),
          SizedBox(width: 150, child: Text(formatModified(i.modified), style: sub)),
        ],
      ),
    );
  }

  Widget _gridTile(FsItem i, bool sel, ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: sel ? scheme.primary.withValues(alpha: 0.18) : null,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          SizedBox(height: 60, child: Center(child: _icon(i, 54))),
          const SizedBox(height: 6),
          Text(
            i.name,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, height: 1.2),
          ),
        ],
      ),
    );
  }

  Widget _statusBar(ColorScheme scheme) {
    final vis = _visible;
    final selItems = vis.where((i) => t.selected.contains(i.path)).toList();
    final selSize = selItems.where((i) => !i.isDir).fold<int>(0, (a, i) => a + i.size);
    final style = TextStyle(fontSize: 12, color: scheme.onSurfaceVariant);
    final hiddenCount = os.prefs.filesShowHidden ? 0 : t.items.where((i) => i.hidden).length;
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4))),
      ),
      child: Row(
        children: [
          if (_busy != null) ...[
            const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(_busy!, overflow: TextOverflow.ellipsis, style: style),
            ),
          ] else ...[
            Text('${vis.length} item${vis.length == 1 ? '' : 's'}', style: style),
            if (hiddenCount > 0) Text('  ·  $hiddenCount hidden', style: style),
            if (selItems.isNotEmpty)
              Text('  ·  ${selItems.length} selected${selSize > 0 ? ' (${formatSize(selSize)})' : ''}', style: style),
            if (!FileClipboard.I.isEmpty)
              Text(
                '  ·  ${FileClipboard.I.paths.length} on clipboard (${FileClipboard.I.cut ? 'cut' : 'copy'})',
                style: style,
              ),
            const Spacer(),
          ],
          if (_disk != null) Text('${formatSize(_disk!.avail)} free of ${formatSize(_disk!.size)}', style: style),
        ],
      ),
    );
  }
}

class _TabChip extends StatelessWidget {
  const _TabChip({
    required this.title,
    required this.icon,
    required this.active,
    required this.highlight,
    required this.onTap,
    required this.onClose,
  });

  final String title;
  final IconData icon;
  final bool active, highlight;
  final VoidCallback onTap, onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTertiaryTapUp: (_) => onClose(),
      child: Material(
        color: highlight
            ? scheme.primary.withValues(alpha: 0.25)
            : active
            ? Theme.of(context).scaffoldBackgroundColor.withValues(alpha: 0)
            : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minWidth: 120, maxWidth: 200),
            padding: const EdgeInsets.only(left: 12, right: 4),
            decoration: BoxDecoration(
              color: active ? scheme.surface : null,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(9)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: active ? scheme.primary : scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    title,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: active ? FontWeight.w600 : null),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  iconSize: 14,
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Close tab (Ctrl+W)',
                  onPressed: onClose,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- properties

class _PropertiesDialog extends StatefulWidget {
  const _PropertiesDialog({required this.paths, required this.trash});
  final List<String> paths;
  final Trash trash;

  @override
  State<_PropertiesDialog> createState() => _PropertiesDialogState();
}

class _PropertiesDialogState extends State<_PropertiesDialog> {
  int? _size;
  int _files = 0, _dirs = 0;
  FileStat? _stat;
  String? _origin;
  int _mode = 0;
  String _owner = '';
  bool _chmodFailed = false;

  bool get single => widget.paths.length == 1;
  String get p => widget.paths.first;

  @override
  void initState() {
    super.initState();
    _compute();
  }

  Future<void> _compute() async {
    if (single) {
      _stat = await FileStat.stat(p);
      _mode = _stat!.mode & 0x1FF;
      if (widget.trash.contains(p)) _origin = await widget.trash.origin(p);
      try {
        final r = await Process.run('stat', ['-c', '%U:%G', p]);
        _owner = '${r.stdout}'.trim();
      } catch (_) {}
      if (mounted) setState(() {});
    }
    var total = 0;
    for (final x in widget.paths) {
      final t = FileSystemEntity.typeSync(x, followLinks: false);
      if (t == FileSystemEntityType.directory) {
        _dirs++;
        try {
          await for (final e in Directory(x).list(recursive: true, followLinks: false)) {
            if (e is File) {
              _files++;
              try {
                total += await e.length();
              } catch (_) {}
            } else if (e is Directory) {
              _dirs++;
            }
            if ((_files + _dirs) % 500 == 0 && mounted) setState(() => _size = total);
          }
        } catch (_) {}
      } else if (t == FileSystemEntityType.file) {
        _files++;
        total += await File(x).length();
      }
    }
    if (mounted) setState(() => _size = total);
  }

  Future<void> _setBit(int bit, bool on) async {
    final m = on ? _mode | bit : _mode & ~bit;
    final ok = await FsOps.chmod(p, m);
    setState(() {
      if (ok) _mode = m;
      _chmodFailed = !ok;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final kind = single
        ? (FileSystemEntity.isDirectorySync(p) ? FileKind.folder : kindOf(baseName(p)))
        : FileKind.other;
    Widget row(String k, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(k, style: TextStyle(color: scheme.onSurfaceVariant)),
          ),
          Expanded(child: SelectableText(v)),
        ],
      ),
    );
    final sizeText = _size == null
        ? 'Calculating…'
        : '${formatSize(_size!)} ($_size bytes)${_dirs > 0 || !single ? ' — $_files files, ${single ? _dirs - 1 : _dirs} folders' : ''}';
    return AlertDialog(
      title: Row(
        children: [
          Icon(single ? kindIcon(kind) : Icons.library_books_outlined, color: kindColor(kind), size: 30),
          const SizedBox(width: 12),
          Expanded(child: Text(single ? baseName(p) : '${widget.paths.length} items', overflow: TextOverflow.ellipsis)),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (single && _stat != null) ...[
                row('Type', kind == FileKind.folder ? 'Folder' : '${kindLabel(FsItem(p, _stat!))} (${mimeOf(p)})'),
                row('Location', dirName(p)),
                if (_origin != null) row('Original location', _origin!),
              ],
              row('Size', sizeText),
              if (single && _stat != null) ...[
                row('Modified', formatModified(_stat!.modified)),
                row('Accessed', formatModified(_stat!.accessed)),
                row('Changed', formatModified(_stat!.changed)),
                if (_owner.isNotEmpty) row('Owner', _owner),
                row(
                  'Permissions',
                  '${permString(_mode, kind == FileKind.folder)}  (${_mode.toRadixString(8).padLeft(3, '0')})',
                ),
                const SizedBox(height: 8),
                Table(
                  defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                  columnWidths: const {0: FixedColumnWidth(80)},
                  children: [
                    TableRow(
                      children: [
                        const SizedBox(),
                        for (final h in ['Read', 'Write', kind == FileKind.folder ? 'Enter' : 'Run'])
                          Center(
                            child: Text(h, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                          ),
                      ],
                    ),
                    for (final (label, shift) in [('Owner', 6), ('Group', 3), ('Others', 0)])
                      TableRow(
                        children: [
                          Text(label),
                          for (final b in [4, 2, 1])
                            Checkbox(
                              value: _mode & (b << shift) != 0,
                              onChanged: (v) => _setBit(b << shift, v ?? false),
                            ),
                        ],
                      ),
                  ],
                ),
                if (_chmodFailed)
                  Text(
                    'You don’t have permission to change this.',
                    style: TextStyle(color: scheme.error, fontSize: 12),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}

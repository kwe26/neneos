import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/apps.dart';
import '../../core/installer.dart';
import '../../core/wine.dart';
import '../../core/os.dart';

/// One directory entry with the stat data the file manager shows.
class FsItem {
  FsItem(this.path, this.stat, {this.linkTarget});

  final String path;
  final FileStat stat;
  final String? linkTarget;

  String get name => baseName(path);
  bool get isDir => stat.type == FileSystemEntityType.directory;
  bool get isLink => linkTarget != null;
  bool get hidden => name.startsWith('.');
  int get size => stat.size;
  DateTime get modified => stat.modified;
  String get ext => extOf(name);
  FileKind get kind => isDir ? FileKind.folder : kindOf(name);
}

String baseName(String p) {
  if (p == '/') return '/';
  final s = p.endsWith('/') ? p.substring(0, p.length - 1) : p;
  return s.substring(s.lastIndexOf('/') + 1);
}

String dirName(String p) {
  final s = p.endsWith('/') && p.length > 1 ? p.substring(0, p.length - 1) : p;
  final i = s.lastIndexOf('/');
  return i <= 0 ? '/' : s.substring(0, i);
}

String joinPath(String dir, String name) => dir == '/' ? '/$name' : '$dir/$name';

String extOf(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 ? '' : name.substring(i + 1).toLowerCase();
}

String formatSize(int b) {
  if (b < 1024) return '$b B';
  const u = ['KB', 'MB', 'GB', 'TB'];
  double v = b / 1024;
  var i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v < 10 ? 1 : 0)} ${u[i]}';
}

String formatModified(DateTime t) {
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final hm = '${two(t.hour)}:${two(t.minute)}';
  if (t.year == now.year && t.month == now.month && t.day == now.day) return 'Today $hm';
  final y = now.subtract(const Duration(days: 1));
  if (t.year == y.year && t.month == y.month && t.day == y.day) return 'Yesterday $hm';
  return '${t.year}-${two(t.month)}-${two(t.day)} $hm';
}

String permString(int mode, bool dir) {
  const c = ['r', 'w', 'x'];
  final b = StringBuffer(dir ? 'd' : '-');
  for (var i = 8; i >= 0; i--) {
    b.write((mode >> i) & 1 == 1 ? c[(8 - i) % 3] : '-');
  }
  return b.toString();
}

// ---------------------------------------------------------------- file kinds

enum FileKind { folder, text, code, image, audio, video, archive, pdf, document, executable, windows, other }

const _kindExt = <FileKind, List<String>>{
  FileKind.text: ['txt', 'md', 'log', 'ini', 'conf', 'cfg', 'csv', 'tsv', 'rst', 'nfo', 'desktop', 'service', 'list'],
  FileKind.code: [
    'dart', 'c', 'h', 'cc', 'cpp', 'hpp', 'py', 'js', 'ts', 'json', 'yaml', 'yml', 'toml', 'xml', 'html', 'css',
    'sh', 'bash', 'zsh', 'rs', 'go', 'java', 'kt', 'rb', 'php', 'lua', 'sql', 'cmake', 'mk', 'swift'
  ],
  FileKind.image: ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'svg', 'ico'],
  FileKind.audio: ['mp3', 'ogg', 'oga', 'flac', 'wav', 'm4a', 'opus', 'aac'],
  FileKind.video: ['mp4', 'mkv', 'webm', 'avi', 'mov', 'ogv', 'm4v'],
  FileKind.archive: ['tar', 'gz', 'tgz', 'xz', 'txz', 'bz2', 'tbz2', 'zst', 'zip', '7z', 'rar', 'deb', 'iso'],
  FileKind.pdf: ['pdf'],
  FileKind.document: ['odt', 'ods', 'odp', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'rtf', 'epub'],
  FileKind.executable: ['appimage', 'run', 'bin'],
  FileKind.windows: ['exe', 'msi', 'bat', 'cmd', 'com', 'lnk'],
};

FileKind kindOf(String name) {
  final e = extOf(name);
  if (e.isEmpty) {
    const textNames = {'readme', 'license', 'makefile', 'dockerfile', 'changelog', 'authors', 'copying', 'todo'};
    return textNames.contains(name.toLowerCase()) ? FileKind.text : FileKind.other;
  }
  for (final k in _kindExt.entries) {
    if (k.value.contains(e)) return k.key;
  }
  return FileKind.other;
}

bool isTextLike(String name) {
  final k = kindOf(name);
  return k == FileKind.text || k == FileKind.code;
}

/// Raster images Flutter can decode (svg is shown as a generic image icon).
bool isViewableImage(String name) => const ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'ico'].contains(extOf(name));

String kindLabel(FsItem i) {
  if (i.isDir) return 'Folder';
  final e = i.ext.toUpperCase();
  return switch (i.kind) {
    FileKind.text => e.isEmpty ? 'Text' : '$e text',
    FileKind.code => '$e source',
    FileKind.image => '$e image',
    FileKind.audio => '$e audio',
    FileKind.video => '$e video',
    FileKind.archive => '$e archive',
    FileKind.pdf => 'PDF document',
    FileKind.document => '$e document',
    FileKind.executable => 'Program',
    FileKind.windows => switch (i.ext) {
        'msi' => 'Windows installer',
        'bat' || 'cmd' => 'Windows script',
        'lnk' => 'Windows shortcut',
        _ => 'Windows program',
      },
    _ => e.isEmpty ? 'File' : '$e file',
  };
}

IconData kindIcon(FileKind k) => switch (k) {
      FileKind.folder => Icons.folder_rounded,
      FileKind.text => Icons.description_outlined,
      FileKind.code => Icons.code_rounded,
      FileKind.image => Icons.image_outlined,
      FileKind.audio => Icons.audiotrack_outlined,
      FileKind.video => Icons.movie_outlined,
      FileKind.archive => Icons.inventory_2_outlined,
      FileKind.pdf => Icons.picture_as_pdf_outlined,
      FileKind.document => Icons.article_outlined,
      FileKind.executable => Icons.memory_rounded,
      FileKind.windows => Icons.window_rounded,
      FileKind.other => Icons.insert_drive_file_outlined,
    };

Color kindColor(FileKind k) => switch (k) {
      FileKind.folder => const Color(0xFFFFB648),
      FileKind.text => const Color(0xFF9AA7B8),
      FileKind.code => const Color(0xFF5CC8FF),
      FileKind.image => const Color(0xFFFF7FAF),
      FileKind.audio => const Color(0xFFB98CFF),
      FileKind.video => const Color(0xFFFF6B6B),
      FileKind.archive => const Color(0xFFC9A26B),
      FileKind.pdf => const Color(0xFFE5534B),
      FileKind.document => const Color(0xFF4F8CFF),
      FileKind.executable => const Color(0xFF51CF66),
      FileKind.windows => const Color(0xFF3FA9F5),
      FileKind.other => const Color(0xFF9A93A3),
    };

/// Rough MIME type, used to match Linux apps' MimeType= lists.
String mimeOf(String name) {
  final e = extOf(name);
  const m = {
    'txt': 'text/plain', 'md': 'text/markdown', 'log': 'text/plain', 'csv': 'text/csv', 'html': 'text/html',
    'xml': 'application/xml', 'json': 'application/json', 'sh': 'application/x-shellscript', 'py': 'text/x-python',
    'c': 'text/x-csrc', 'h': 'text/x-chdr', 'cpp': 'text/x-c++src', 'js': 'application/javascript', 'css': 'text/css',
    'png': 'image/png', 'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'gif': 'image/gif', 'webp': 'image/webp',
    'svg': 'image/svg+xml', 'bmp': 'image/bmp', 'mp3': 'audio/mpeg', 'ogg': 'audio/ogg', 'flac': 'audio/flac',
    'wav': 'audio/x-wav', 'mp4': 'video/mp4', 'mkv': 'video/x-matroska', 'webm': 'video/webm', 'pdf': 'application/pdf',
    'zip': 'application/zip', 'tar': 'application/x-tar', 'gz': 'application/gzip', 'xz': 'application/x-xz',
  };
  if (m.containsKey(e)) return m[e]!;
  if (isTextLike(name)) return 'text/plain';
  return 'application/octet-stream';
}

// ---------------------------------------------------------------- open with

/// Something that can open a file: a built-in app or a Linux app.
class OpenHandler {
  OpenHandler(this.id, this.name, {this.linux, this.builtin});
  final String id; // 'editor', 'viewer', 'linux:<id>'
  final String name;
  final LinuxApp? linux;
  final AppDef? builtin;
}

List<OpenHandler> handlersFor(String path, {bool all = false}) {
  final os = NeneOS.I;
  final name = baseName(path);
  final out = <OpenHandler>[];
  void b(String id) {
    final d = os.apps.get(id);
    if (d != null) out.add(OpenHandler(id, d.name, builtin: d));
  }

  if (name.toLowerCase().endsWith('.iso') && InstallerService.available && InstallerService.bootMode == BootMode.installed) {
    final d = os.apps.get('installer');
    if (d != null) out.add(OpenHandler('installer', 'Update NeneOS', builtin: d));
  }
  if (name.toLowerCase().endsWith('.apk') && (os.atl.available || os.android.available)) b('android-install');
  // Windows programs: Wine (or a pointer to Settings › Windows apps)
  if (WineService.isWindowsFile(name) && WineService.available) {
    out.add(OpenHandler('wine', WineService.I.enabled ? 'Wine (Windows)' : 'Wine (turn on in Settings)'));
  }
  if (isViewableImage(name)) b('viewer');
  if (isTextLike(name) || kindOf(name) == FileKind.other) b('editor');
  if (all) {
    if (!out.any((h) => h.id == 'editor')) b('editor');
    if (!out.any((h) => h.id == 'viewer')) b('viewer');
  }
  if (os.x11.enabled) {
    final mime = mimeOf(name);
    final major = mime.split('/').first;
    for (final a in os.apps.linux) {
      final match = a.mimeTypes.contains(mime) ||
          a.mimeTypes.contains('$major/*') ||
          (major == 'text' && a.mimeTypes.contains('text/plain'));
      if (all ? a.acceptsFiles || match : match) out.add(OpenHandler('linux:${a.id}', a.name, linux: a));
    }
  }
  return out;
}

/// Open [path] with [handlerId] (or the remembered/first handler).
/// Returns false when nothing can open it (caller shows "Open with…").
bool openFile(String path, {String? handlerId}) {
  final os = NeneOS.I;
  final ext = extOf(baseName(path));
  var id = handlerId ?? os.prefs.openWith[ext];
  if (id != null && id.startsWith('linux:') && !os.x11.enabled) id = null;
  if (id == null) {
    final hs = handlersFor(path);
    if (hs.isEmpty) return false;
    id = hs.first.id;
  }
  if (id == 'wine') {
    WineService.I.open(path);
  } else if (id.startsWith('linux:')) {
    os.openApp(id, args: {'files': [path]});
  } else {
    os.openApp(id, args: {'path': path});
  }
  return true;
}

// ---------------------------------------------------------------- clipboard

class FileClipboard extends ChangeNotifier {
  FileClipboard._();
  static final I = FileClipboard._();

  List<String> paths = [];
  bool cut = false;

  void set(List<String> p, {required bool cut}) {
    paths = List.of(p);
    this.cut = cut;
    notifyListeners();
  }

  void clear() {
    paths = [];
    notifyListeners();
  }

  bool get isEmpty => paths.isEmpty;
}

// ---------------------------------------------------------------- operations

class FsOps {
  static Future<List<FsItem>> list(String dir) async {
    final out = <FsItem>[];
    await for (final e in Directory(dir).list(followLinks: false)) {
      try {
        String? target;
        var st = await e.stat(); // follows links
        if (e is Link) {
          target = await e.target();
          if (st.type == FileSystemEntityType.notFound) st = await FileStat.stat(e.path);
        }
        out.add(FsItem(e.path, st, linkTarget: target));
      } catch (_) {}
    }
    return out;
  }

  /// A name in [dir] that doesn't exist yet: "name", "name (2)", ...
  static String uniqueName(String dir, String name) {
    if (FileSystemEntity.typeSync(joinPath(dir, name), followLinks: false) == FileSystemEntityType.notFound) {
      return name;
    }
    final e = extOf(name);
    final stem = e.isEmpty ? name : name.substring(0, name.length - e.length - 1);
    for (var i = 2;; i++) {
      final cand = e.isEmpty ? '$stem ($i)' : '$stem ($i).$e';
      if (FileSystemEntity.typeSync(joinPath(dir, cand), followLinks: false) == FileSystemEntityType.notFound) {
        return cand;
      }
    }
  }

  static Future<void> copy(String src, String destDir, {void Function(String)? progress}) async {
    final name = uniqueName(destDir, baseName(src));
    await _copy(src, joinPath(destDir, name), progress);
  }

  static Future<void> _copy(String src, String dst, void Function(String)? progress) async {
    final type = FileSystemEntity.typeSync(src, followLinks: false);
    progress?.call(baseName(src));
    if (type == FileSystemEntityType.link) {
      await Link(dst).create(await Link(src).target());
    } else if (type == FileSystemEntityType.directory) {
      if (dst == src || dst.startsWith('$src/')) throw const FileSystemException('Cannot copy a folder into itself');
      await Directory(dst).create();
      await for (final e in Directory(src).list(followLinks: false)) {
        await _copy(e.path, joinPath(dst, baseName(e.path)), progress);
      }
    } else {
      await File(src).copy(dst);
    }
  }

  static Future<void> move(String src, String destDir, {void Function(String)? progress}) async {
    if (dirName(src) == destDir) return;
    if (destDir == src || destDir.startsWith('$src/')) {
      throw const FileSystemException('Cannot move a folder into itself');
    }
    final dst = joinPath(destDir, uniqueName(destDir, baseName(src)));
    progress?.call(baseName(src));
    try {
      await _entity(src).rename(dst);
    } on FileSystemException {
      // across file systems: copy then delete
      await _copy(src, dst, progress);
      await _entity(src).delete(recursive: true);
    }
  }

  static FileSystemEntity _entity(String p) => switch (FileSystemEntity.typeSync(p, followLinks: false)) {
        FileSystemEntityType.directory => Directory(p),
        FileSystemEntityType.link => Link(p),
        _ => File(p),
      };

  static Future<void> deletePermanently(String p) => _entity(p).delete(recursive: true);

  static Future<String> rename(String p, String newName) async {
    if (newName.contains('/') || newName.isEmpty || newName == '.' || newName == '..') {
      throw const FileSystemException('Invalid name');
    }
    final dst = joinPath(dirName(p), newName);
    if (FileSystemEntity.typeSync(dst, followLinks: false) != FileSystemEntityType.notFound) {
      throw const FileSystemException('A file with that name already exists');
    }
    await _entity(p).rename(dst);
    return dst;
  }

  static Future<int> du(String p) async {
    var total = 0;
    final t = FileSystemEntity.typeSync(p, followLinks: false);
    if (t == FileSystemEntityType.directory) {
      try {
        await for (final e in Directory(p).list(recursive: true, followLinks: false)) {
          if (e is File) {
            try {
              total += await e.length();
            } catch (_) {}
          }
        }
      } catch (_) {}
    } else if (t == FileSystemEntityType.file) {
      total = await File(p).length();
    }
    return total;
  }

  static Future<({int size, int avail})?> diskSpace(String p) async {
    try {
      final r = await Process.run('df', ['-B1', '--output=size,avail', p]);
      final lines = (r.stdout as String).trim().split('\n');
      if (lines.length < 2) return null;
      final f = lines[1].trim().split(RegExp(r'\s+'));
      return (size: int.parse(f[0]), avail: int.parse(f[1]));
    } catch (_) {
      return null;
    }
  }

  static Future<bool> chmod(String p, int mode) async =>
      (await Process.run('chmod', [mode.toRadixString(8), p])).exitCode == 0;

  /// Create an archive of [paths] (all in one folder) as [dest] (.tar.gz/.tar.xz/.tar.zst/.zip by extension).
  static Future<ProcessResult> compress(List<String> paths, String dest) {
    final dir = dirName(paths.first);
    final names = paths.map(baseName).toList();
    final flag = dest.endsWith('.xz')
        ? '-J'
        : dest.endsWith('.zst')
            ? '--zstd'
            : '-z';
    return Process.run('tar', ['-C', dir, flag, '-cf', dest, '--', ...names]);
  }

  static bool canExtract(String name) =>
      RegExp(r'\.(tar|tar\.gz|tgz|tar\.xz|txz|tar\.bz2|tbz2|tar\.zst|gz|xz)$').hasMatch(name.toLowerCase());

  /// Extract a tar archive into a new folder next to it.
  static Future<ProcessResult> extract(String archive) async {
    final dir = dirName(archive);
    var stem = baseName(archive).replaceAll(RegExp(r'\.(tar\.\w+|tgz|txz|tbz2|tar)$', caseSensitive: false), '');
    stem = uniqueName(dir, stem);
    final out = joinPath(dir, stem);
    await Directory(out).create();
    return Process.run('tar', ['-xf', archive, '-C', out]);
  }
}

// ---------------------------------------------------------------- trash

/// freedesktop.org Trash in the user's home (~/.local/share/Trash).
class Trash {
  Trash(this.home);
  final String home;

  String get root => '$home/.local/share/Trash';
  String get files => '$root/files';
  String get info => '$root/info';

  bool contains(String p) => p == files || p.startsWith('$files/');

  Future<void> _ensure() async {
    await Directory(files).create(recursive: true);
    await Directory(info).create(recursive: true);
  }

  Future<void> trash(String p) async {
    await _ensure();
    final name = FsOps.uniqueName(files, baseName(p));
    final now = DateTime.now().toIso8601String().split('.').first;
    await File('$info/$name.trashinfo')
        .writeAsString('[Trash Info]\nPath=${Uri.encodeFull(p)}\nDeletionDate=$now\n');
    try {
      await FsOps._entity(p).rename('$files/$name');
    } on FileSystemException {
      await FsOps._copy(p, '$files/$name', null);
      await FsOps._entity(p).delete(recursive: true);
    }
  }

  /// Where a trashed item came from (null if unknown).
  Future<String?> origin(String trashedPath) async {
    final f = File('$info/${baseName(trashedPath)}.trashinfo');
    if (!await f.exists()) return null;
    for (final l in await f.readAsLines()) {
      if (l.startsWith('Path=')) return Uri.decodeFull(l.substring(5));
    }
    return null;
  }

  Future<String> restore(String trashedPath) async {
    final o = await origin(trashedPath) ?? joinPath(home, baseName(trashedPath));
    final dir = dirName(o);
    await Directory(dir).create(recursive: true);
    final dst = joinPath(dir, FsOps.uniqueName(dir, baseName(o)));
    await FsOps._entity(trashedPath).rename(dst);
    final inf = File('$info/${baseName(trashedPath)}.trashinfo');
    if (await inf.exists()) await inf.delete();
    return dst;
  }

  Future<void> deleteForever(String trashedPath) async {
    await FsOps.deletePermanently(trashedPath);
    final inf = File('$info/${baseName(trashedPath)}.trashinfo');
    if (await inf.exists()) await inf.delete();
  }

  Future<void> empty() async {
    for (final d in [files, info]) {
      final dir = Directory(d);
      if (!await dir.exists()) continue;
      await for (final e in dir.list(followLinks: false)) {
        await e.delete(recursive: true);
      }
    }
  }

  Future<int> count() async {
    final d = Directory(files);
    if (!await d.exists()) return 0;
    return d.list().length;
  }
}

/// Standard folders inside the user's home; created on first use.
const userFolders = [
  ('Desktop', Icons.desktop_windows_outlined),
  ('Documents', Icons.description_outlined),
  ('Downloads', Icons.download_outlined),
  ('Pictures', Icons.image_outlined),
  ('Music', Icons.music_note_outlined),
  ('Videos', Icons.movie_outlined),
];

Future<void> ensureUserFolders(String home) async {
  for (final (name, _) in userFolders) {
    try {
      await Directory(joinPath(home, name)).create(recursive: true);
    } catch (_) {}
  }
}

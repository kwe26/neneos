import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../apps/files/fs.dart';
import '../shell/shell.dart' show wallpapers, wallpaperAsset;
import 'os.dart';
import 'storage.dart';

NeneOS get _os => NeneOS.I;

/// Custom wallpapers: the user's own picture, copied into NeneOS's data
/// folder so it keeps working if the original is moved or deleted, and
/// so the sign-in screen can show it too. `prefs.wallpaper` then holds the
/// copy's absolute path instead of a built-in id.
class Wallpapers {
  static const maxBytes = 64 * 1024 * 1024;
  static const fits = <String, String>{
    'fill': 'Fill',
    'fit': 'Fit',
    'stretch': 'Stretch',
    'center': 'Centre',
    'tile': 'Tile',
  };

  static bool isCustom(String id) => id.startsWith('/');

  static Directory get dir => Directory('${Storage.root.path}/wallpapers');

  /// Copy [src] in as the signed-in user's wallpaper and select it.
  /// Returns an error message, or null on success.
  static Future<String?> setFromFile(String src) async {
    final f = File(src);
    try {
      final st = await f.stat();
      if (st.type != FileSystemEntityType.file) return 'That isn’t a file.';
      if (st.size == 0) return 'The file is empty.';
      if (st.size > maxBytes) return 'The picture is too large (over 64 MB).';
      final bytes = await f.readAsBytes();
      // Read the header only: is this a picture Flutter can show?
      final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
      final ui.ImageDescriptor desc;
      try {
        desc = await ui.ImageDescriptor.encoded(buf);
      } catch (_) {
        buf.dispose();
        return 'NeneOS can’t read that picture. Try a PNG, JPEG, WebP, GIF or BMP file.';
      }
      final w = desc.width, h = desc.height;
      desc.dispose();
      buf.dispose();
      if (w < 16 || h < 16) return 'The picture is too small.';
      if (w * h > 120000000) return 'The picture has too many pixels.';

      final owner = _os.user?.id ?? 'guest';
      await dir.create(recursive: true);
      var ext = extOf(baseName(src));
      if (!isViewableImage('x.$ext')) ext = 'img';
      final dest = File('${dir.path}/$owner-${DateTime.now().millisecondsSinceEpoch}.$ext');
      await dest.writeAsBytes(bytes, flush: true);
      _os.updatePrefs((p) => p.wallpaper = dest.path);
      _cleanup(owner, keep: dest.path);
      return null;
    } catch (e) {
      return 'Couldn’t use that picture: $e';
    }
  }

  /// Back to a built-in wallpaper: the user's copies are no longer needed.
  static void choose(String id) {
    _os.updatePrefs((p) => p.wallpaper = id);
    _cleanup(_os.user?.id ?? 'guest');
  }

  static void _cleanup(String owner, {String? keep}) {
    try {
      for (final e in dir.listSync()) {
        if (e is File && baseName(e.path).startsWith('$owner-') && e.path != keep) e.deleteSync();
      }
    } catch (_) {}
  }

  /// Forget an account's wallpaper copies (account removed).
  static void forget(String owner) => _cleanup(owner);

  /// Image for a wallpaper id: built-in asset or the user's copy (scaled
  /// down on decode, so a huge photo doesn't hold hundreds of MB).
  static ImageProvider image(String id, {bool thumb = false, bool small = false}) {
    if (isCustom(id) && File(id).existsSync()) {
      return ResizeImage(FileImage(File(id)),
          width: thumb ? 320 : small ? 640 : 3840, policy: ResizeImagePolicy.fit, allowUpscaling: false);
    }
    return AssetImage(wallpaperAsset(isCustom(id) ? 'nene' : id, thumb: thumb));
  }
}

/// The wallpaper, drawn full screen ([blur] for the sign-in and setup
/// screens).
class WallpaperView extends StatelessWidget {
  const WallpaperView({super.key, required this.id, this.fit = 'fill', this.blur = false});

  final String id;
  final String fit;
  final bool blur;

  @override
  Widget build(BuildContext context) {
    final custom = Wallpapers.isCustom(id) && File(id).existsSync();
    if (!custom) {
      return Image.asset(wallpaperAsset(wallpapers.containsKey(id) ? id : 'nene', blur: blur),
          key: ValueKey('$id$blur'), fit: BoxFit.cover, gaplessPlayback: true, filterQuality: FilterQuality.medium);
    }
    final tile = fit == 'tile';
    Widget img = Image(
      key: ValueKey(id),
      // the blurred one is decoded small: cheap to blur, and looks the same
      image: Wallpapers.image(id, small: blur),
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      repeat: tile ? ImageRepeat.repeat : ImageRepeat.noRepeat,
      alignment: tile ? Alignment.topLeft : Alignment.center,
      fit: switch (fit) {
        'fit' => BoxFit.contain,
        'stretch' => BoxFit.fill,
        'center' || 'tile' => BoxFit.none,
        _ => BoxFit.cover,
      },
      errorBuilder: (_, _, _) => Image.asset(wallpaperAsset('nene', blur: blur), fit: BoxFit.cover),
    );
    img = ColoredBox(color: Colors.black, child: SizedBox.expand(child: img));
    if (blur) {
      img = ClipRect(child: RepaintBoundary(child: ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18), child: img)));
    }
    return img;
  }
}

/// A small picture browser for choosing a wallpaper: starts in Pictures,
/// can go anywhere in the user's home and on mounted drives.
Future<String?> pickImage(BuildContext context, {String title = 'Choose a picture'}) =>
    showDialog<String>(context: context, builder: (_) => _ImagePicker(title: title));

class _ImagePicker extends StatefulWidget {
  const _ImagePicker({required this.title});
  final String title;

  @override
  State<_ImagePicker> createState() => _ImagePickerState();
}

class _ImagePickerState extends State<_ImagePicker> {
  late final String home = _os.userHome;
  late String path = Directory('$home/Pictures').existsSync() ? '$home/Pictures' : home;
  List<FileSystemEntity> dirs = [], images = [];
  bool truncated = false;

  /// Mounted USB sticks and disks (udisks mounts them under `/run/media/<user>`).
  late final List<String> drives = () {
    final user = Platform.environment['USER'] ?? 'webos';
    try {
      return Directory('/run/media/$user').listSync().whereType<Directory>().map((d) => d.path).toList()..sort();
    } catch (_) {
      return <String>[];
    }
  }();

  bool get _atRoot => path == home || drives.contains(path);

  String get _label {
    if (path == home || path.startsWith('$home/')) return 'Home${path.substring(home.length)}';
    for (final d in drives) {
      if (path == d || path.startsWith('$d/')) return '${baseName(d)}${path.substring(d.length)}';
    }
    return path;
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final d = <FileSystemEntity>[], i = <FileSystemEntity>[];
    truncated = false;
    try {
      for (final e in Directory(path).listSync(followLinks: false)) {
        final n = baseName(e.path);
        if (n.startsWith('.')) continue;
        if (e is Directory) {
          d.add(e);
        } else if (e is File && isViewableImage(n)) {
          if (i.length >= 400) {
            truncated = true;
            continue;
          }
          i.add(e);
        }
      }
    } catch (_) {}
    int by(FileSystemEntity a, FileSystemEntity b) => baseName(a.path).toLowerCase().compareTo(baseName(b.path).toLowerCase());
    d.sort(by);
    i.sort(by);
    setState(() {
      dirs = d;
      images = i;
    });
  }

  void _go(String p) {
    path = p;
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      title: Text(widget.title),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      content: SizedBox(
        width: 640,
        height: 420,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final (name, icon) in userFolders)
              if (name != 'Music' && name != 'Videos')
                ActionChip(
                  avatar: Icon(icon, size: 16),
                  label: Text(name),
                  onPressed: () => _go('$home/$name'),
                ),
            ActionChip(avatar: const Icon(Icons.home_outlined, size: 16), label: const Text('Home'), onPressed: () => _go(home)),
            for (final d in drives)
              ActionChip(avatar: const Icon(Icons.usb, size: 16), label: Text(baseName(d)), onPressed: () => _go(d)),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            IconButton(
              tooltip: 'Up',
              onPressed: _atRoot ? null : () => _go(dirName(path)),
              icon: const Icon(Icons.arrow_upward),
            ),
            Expanded(child: Text(_label, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall)),
          ]),
          const SizedBox(height: 4),
          Expanded(
            child: dirs.isEmpty && images.isEmpty
                ? Center(
                    child: Text('No pictures here. Save one to Pictures, or look in another folder.',
                        textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant)))
                : GridView.extent(
                    maxCrossAxisExtent: 150,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 1.25,
                    children: [
                      for (final d in dirs)
                        _Tile(
                          label: baseName(d.path),
                          onTap: () => _go(d.path),
                          child: Icon(Icons.folder, size: 44, color: scheme.primary),
                        ),
                      for (final f in images)
                        _Tile(
                          label: baseName(f.path),
                          onTap: () => Navigator.pop(context, f.path),
                          child: Image(
                            image: ResizeImage(FileImage(File(f.path)), width: 200, policy: ResizeImagePolicy.fit),
                            fit: BoxFit.cover,
                            width: double.infinity,
                            errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: scheme.outline),
                          ),
                        ),
                    ],
                  ),
          ),
          if (truncated)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('Showing the first 400 pictures.', style: theme.textTheme.bodySmall),
            ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.label, required this.onTap, required this.child});
  final String label;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Column(children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                alignment: Alignment.center,
                child: child,
              ),
            ),
          ),
          const SizedBox(height: 3),
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
        ]),
      );
}

/// "Set as wallpaper" from Files, the desktop or the image viewer.
Future<void> setWallpaperFrom(String path) async {
  final err = await Wallpapers.setFromFile(path);
  if (err == null) {
    _os.notify('Wallpaper changed', baseName(path), icon: Icons.wallpaper);
  } else {
    _os.notify('Couldn’t set the wallpaper', err, icon: Icons.error_outline);
  }
}

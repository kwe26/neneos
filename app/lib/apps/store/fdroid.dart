import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/atl.dart';
import '../../core/os.dart';

/// An Android app in F-Droid's catalogue (see /opt/nene/fdroid-catalog).
class DroidApp {
  DroidApp.fromJson(Map<String, dynamic> j)
      : id = j['id'] as String,
        name = j['name'] as String? ?? j['id'] as String,
        summary = j['summary'] as String? ?? '',
        desc = j['desc'] as String? ?? '',
        icon = j['icon'] as String? ?? '',
        cats = (j['cats'] as List?)?.cast<String>() ?? const [],
        updated = j['updated'] as int? ?? 0,
        license = j['license'] as String? ?? '',
        web = j['web'] as String? ?? '',
        author = j['author'] as String? ?? '',
        version = j['version'] as String? ?? '',
        versionCode = j['vc'] as int? ?? 0,
        apk = j['apk'] as String,
        sha256 = j['sha256'] as String? ?? '',
        size = j['size'] as int? ?? 0,
        native = j['native'] as bool? ?? false,
        x86Only32 = j['x86_32'] as bool? ?? false,
        antiFeatures = (j['antiFeatures'] as List?)?.cast<String>() ?? const [];

  final String id, name, summary, desc, icon, license, web, author, version, apk, sha256;
  final List<String> cats, antiFeatures;
  final int updated, versionCode, size;

  /// Ships x86-64 native code (games, media apps); otherwise pure Java/Kotlin.
  final bool native;

  /// Only 32-bit x86 native code, which ATL (64-bit) can't load.
  final bool x86Only32;

  String get _search => '$name\n$summary\n$id'.toLowerCase();
}

/// One download + install of an Android app from F-Droid.
class DroidJob {
  DroidJob(this.app);
  final DroidApp app;
  double progress = 0; // download, 0..1
  String status = 'Queued';
  String? error;
  bool done = false;
}

/// F-Droid (https://f-droid.org), the catalogue of free and open-source
/// Android apps, as a section of the Store. The catalogue is F-Droid's
/// repository index boiled down to the apps that can run here: the image
/// ships one built at build time, and the Store refreshes it in the
/// background (/opt/nene/fdroid-catalog) when it is a few days old. Apps
/// are downloaded from F-Droid, checked against the index's SHA-256 and
/// installed with Android Translation Layer.
class FDroid extends ChangeNotifier {
  FDroid._();
  static final FDroid I = FDroid._();

  static const bundledPath = '/usr/share/nene/fdroid/catalog.json';
  static String get _home => Platform.environment['HOME'] ?? '/home/webos';
  static String get cachePath => '$_home/.cache/nene/fdroid-catalog.json';
  static String get _apkDir => '$_home/.cache/nene/apk';

  List<DroidApp> apps = const [];
  DateTime? catalogueDate;
  bool loading = false;
  bool refreshing = false;
  String? error;
  final Map<String, DroidJob> jobs = {};

  /// F-Droid's categories, most apps first.
  List<String> categories = const [];

  Future<void>? _loading;

  Future<void> ensureLoaded() => _loading ??= _load().then((_) {
        // a few days old: fetch a fresh one in the background
        final d = catalogueDate;
        if (d == null || DateTime.now().difference(d).inDays >= 3) unawaited(refresh());
      });

  String? get _newestFile {
    final c = File(cachePath), b = File(bundledPath);
    if (c.existsSync() && (!b.existsSync() || c.lastModifiedSync().isAfter(b.lastModifiedSync()))) return c.path;
    return b.existsSync() ? b.path : null;
  }

  Future<void> _load() async {
    final path = _newestFile;
    if (path == null) {
      error = 'No catalogue yet';
      notifyListeners();
      return;
    }
    loading = true;
    notifyListeners();
    try {
      final (list, ts) = await Isolate.run(() {
        final j = jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
        return (
          [for (final a in j['apps'] as List) DroidApp.fromJson(a as Map<String, dynamic>)],
          j['timestamp'] as int? ?? 0,
        );
      });
      apps = list;
      catalogueDate = ts > 0 ? DateTime.fromMillisecondsSinceEpoch(ts) : File(path).lastModifiedSync();
      final counts = <String, int>{};
      for (final a in apps) {
        for (final c in a.cats) {
          counts[c] = (counts[c] ?? 0) + 1;
        }
      }
      categories = counts.keys.toList()..sort((a, b) => counts[b]!.compareTo(counts[a]!));
      error = null;
    } catch (e) {
      error = '$e';
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// Fetch F-Droid's current index and rebuild the catalogue.
  Future<void> refresh() async {
    if (refreshing) return;
    refreshing = true;
    notifyListeners();
    try {
      final r = await Process.run('/opt/nene/fdroid-catalog', [cachePath]);
      if (r.exitCode == 0) await _load();
    } catch (_) {
    } finally {
      refreshing = false;
      notifyListeners();
    }
  }

  List<DroidApp> search(String q) {
    final t = q.toLowerCase().trim();
    if (t.isEmpty) return apps;
    final hits = apps.where((a) => a._search.contains(t)).toList();
    // names that start with the query first
    hits.sort((a, b) {
      final sa = a.name.toLowerCase().startsWith(t) ? 0 : 1, sb = b.name.toLowerCase().startsWith(t) ? 0 : 1;
      return sa.compareTo(sb);
    });
    return hits;
  }

  List<DroidApp> inCategory(String c) => apps.where((a) => a.cats.contains(c)).toList();

  DroidApp? byId(String id) => apps.where((a) => a.id == id).firstOrNull;

  DroidJob? jobFor(String id) {
    final j = jobs[id];
    return j != null && !j.done ? j : null;
  }

  bool isInstalled(String id) => AtlService.I.apps.any((a) => a.package == id);

  Future<void> install(DroidApp app) async {
    if (jobFor(app.id) != null) return;
    final job = DroidJob(app)..status = 'Downloading';
    jobs[app.id] = job;
    notifyListeners();
    final file = File('$_apkDir/${app.id}.apk');
    try {
      await Directory(_apkDir).create(recursive: true);
      final client = HttpClient()..userAgent = 'NeneOS-Store';
      try {
        final req = await client.getUrl(Uri.parse(app.apk));
        final res = await req.close();
        if (res.statusCode != 200) throw 'download failed (HTTP ${res.statusCode})';
        final total = res.contentLength > 0 ? res.contentLength : app.size;
        final sink = file.openWrite();
        final digest = AccumulatorSink<Digest>();
        final hasher = sha256.startChunkedConversion(digest);
        var got = 0;
        var lastNotify = DateTime.now();
        await for (final chunk in res) {
          sink.add(chunk);
          hasher.add(chunk);
          got += chunk.length;
          if (total > 0) job.progress = got / total;
          if (DateTime.now().difference(lastNotify).inMilliseconds > 150) {
            lastNotify = DateTime.now();
            notifyListeners();
          }
        }
        await sink.close();
        hasher.close();
        if (app.sha256.isNotEmpty && digest.events.single.toString() != app.sha256) {
          throw 'the download is damaged (checksum mismatch)';
        }
      } finally {
        client.close();
      }
      job
        ..progress = 1
        ..status = 'Installing';
      notifyListeners();
      final r = await AtlService.I.installApk(file.path);
      if (r.error != null) throw r.error!;
      job.status = 'Installed';
      NeneOS.I.notify('Installed ${app.name}', 'Find it in Start, or open it here.', icon: Icons.check_circle_outline);
    } catch (e) {
      job.error = '$e';
      NeneOS.I.notify('Couldn’t install ${app.name}', '$e', icon: Icons.error_outline);
    } finally {
      job.done = true;
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
      notifyListeners();
    }
  }

  void clearFinished() {
    jobs.removeWhere((_, j) => j.done);
    notifyListeners();
  }
}

/// Collects the single result of a chunked hash (package:crypto).
class AccumulatorSink<T> implements Sink<T> {
  final events = <T>[];
  @override
  void add(T event) => events.add(event);
  @override
  void close() {}
}

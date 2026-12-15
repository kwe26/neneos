import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// An app as listed by the Flathub API (collections and search).
class StoreApp {
  StoreApp({
    required this.id,
    required this.name,
    required this.summary,
    this.icon,
    this.developer = '',
    this.verified = false,
    this.installs = 0,
    this.category = '',
  });

  factory StoreApp.fromJson(Map<String, dynamic> j) => StoreApp(
        id: (j['app_id'] ?? j['id'] ?? '') as String,
        name: (j['name'] ?? '') as String,
        summary: (j['summary'] ?? '') as String,
        icon: j['icon'] as String?,
        developer: (j['developer_name'] ?? '') as String? ?? '',
        verified: j['verification_verified'] == true,
        installs: (j['installs_last_month'] as num?)?.toInt() ?? 0,
        category: (j['main_categories'] is String ? j['main_categories'] : '') as String,
      );

  final String id;
  final String name;
  final String summary;
  final String? icon;
  final String developer;
  final bool verified;
  final int installs;
  final String category;
}

class Screenshot {
  Screenshot(this.url, this.caption);
  final String url;
  final String caption;
}

/// Full details of one app (appstream + summary endpoints).
class StoreDetails {
  StoreDetails({
    required this.app,
    required this.description,
    required this.screenshots,
    this.version = '',
    this.releaseDate,
    this.releaseNotes = '',
    this.license = '',
    this.homepage,
    this.downloadSize = 0,
    this.installedSize = 0,
    this.free = true,
    this.categories = const [],
  });

  final StoreApp app;
  final String description; // plain text with "• " bullets
  final List<Screenshot> screenshots;
  final String version;
  final DateTime? releaseDate;
  final String releaseNotes;
  final String license;
  final String? homepage;
  final int downloadSize;
  final int installedSize;
  final bool free;
  final List<String> categories;
}

/// Flathub's public JSON API (https://flathub.org/api/v2).
class Flathub {
  Flathub._();
  static final Flathub I = Flathub._();

  static const base = 'https://flathub.org/api/v2';
  final _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..userAgent = 'NeneOS-Store/1.0';
  final Map<String, Object> _cache = {};

  static const categories = <String, String>{
    'AudioVideo': 'Audio & Video',
    'Development': 'Developer Tools',
    'Education': 'Education',
    'Game': 'Games',
    'Graphics': 'Graphics & Photography',
    'Network': 'Networking',
    'Office': 'Productivity',
    'Science': 'Science',
    'System': 'System',
    'Utility': 'Utilities',
  };

  Future<Object?> _get(String path, {Object? body}) async {
    final key = '$path ${body ?? ''}';
    final hit = _cache[key];
    if (hit != null) return hit;
    final uri = Uri.parse('$base/$path');
    final req = body == null ? await _client.getUrl(uri) : await _client.postUrl(uri);
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final res = await req.close().timeout(const Duration(seconds: 25));
    final text = await res.transform(utf8.decoder).join();
    if (res.statusCode != 200) throw HttpException('Flathub answered ${res.statusCode}', uri: uri);
    final data = jsonDecode(text) as Object;
    _cache[key] = data;
    return data;
  }

  List<StoreApp> _hits(Object? d) {
    final hits = d is Map ? d['hits'] : d;
    if (hits is! List) return [];
    return [
      for (final h in hits)
        if (h is Map) StoreApp.fromJson(Map<String, dynamic>.from(h)),
    ].where((a) => a.id.isNotEmpty).toList();
  }

  /// popular, trending, recently-updated, recently-added
  Future<List<StoreApp>> collection(String name, {int perPage = 24}) async =>
      _hits(await _get('collection/$name?page=1&per_page=$perPage'));

  Future<List<StoreApp>> category(String name, {int perPage = 48}) async =>
      _hits(await _get('collection/category/${name.toLowerCase()}?page=1&per_page=$perPage'));

  Future<List<StoreApp>> search(String query) async =>
      _hits(await _get('search', body: {'query': query, 'filters': <Object>[]}));

  Future<StoreDetails> details(String id) async {
    final a = Map<String, dynamic>.from(await _get('appstream/$id') as Map);
    Map<String, dynamic> sum = {};
    try {
      sum = Map<String, dynamic>.from(await _get('summary/$id') as Map);
    } catch (_) {}
    final shots = <Screenshot>[];
    for (final s in (a['screenshots'] as List?) ?? const []) {
      if (s is! Map) continue;
      final sizes = ((s['sizes'] as List?) ?? const []).whereType<Map>().toList();
      if (sizes.isEmpty) continue;
      // the ~750 px wide rendition is plenty for the window; fall back to any
      sizes.sort((x, y) => (int.tryParse('${x['width']}') ?? 0).compareTo(int.tryParse('${y['width']}') ?? 0));
      final pick = sizes.firstWhere((z) => (int.tryParse('${z['width']}') ?? 0) >= 700, orElse: () => sizes.last);
      shots.add(Screenshot('${pick['src']}', '${s['caption'] ?? ''}'));
    }
    final rel = ((a['releases'] as List?) ?? const []).whereType<Map>().firstOrNull;
    final ts = int.tryParse('${rel?['timestamp'] ?? ''}');
    final urls = a['urls'] is Map ? Map<String, dynamic>.from(a['urls'] as Map) : const <String, dynamic>{};
    final app = StoreApp(
      id: id,
      name: (a['name'] ?? id) as String,
      summary: (a['summary'] ?? '') as String,
      icon: a['icon'] as String?,
      developer: (a['developer_name'] ?? '') as String? ?? '',
      verified: a['metadata'] is Map &&
          '${(a['metadata'] as Map)['flathub::verification::verified']}' == 'true',
    );
    return StoreDetails(
      app: app,
      description: htmlToText('${a['description'] ?? ''}'),
      screenshots: shots,
      version: '${rel?['version'] ?? ''}',
      releaseDate: ts == null ? null : DateTime.fromMillisecondsSinceEpoch(ts * 1000),
      releaseNotes: htmlToText('${rel?['description'] ?? ''}'),
      license: '${a['project_license'] ?? ''}',
      homepage: urls['homepage'] as String?,
      downloadSize: (sum['download_size'] as num?)?.toInt() ?? 0,
      installedSize: (sum['installed_size'] as num?)?.toInt() ?? 0,
      free: a['is_free_license'] != false,
      categories: ((a['categories'] as List?) ?? const []).map((e) => '$e').toList(),
    );
  }

  /// AppStream descriptions are a small HTML subset (<p>, <ul>/<ol>, <li>, <em>, <code>).
  static String htmlToText(String html) {
    var s = html.replaceAll(RegExp(r'\s+'), ' ');
    s = s.replaceAll(RegExp(r'<li[^>]*>', caseSensitive: false), '\n• ');
    s = s.replaceAll(RegExp(r'</p>|<br\s*/?>|</ul>|</ol>', caseSensitive: false), '\n\n');
    s = s.replaceAll(RegExp(r'<[^>]+>'), '');
    s = s
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'");
    s = s.split('\n').map((l) => l.trim()).join('\n');
    return s.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  }
}

/// A Flatpak app present in the user (or system) installation.
class InstalledApp {
  InstalledApp(this.id, this.name, this.version, this.size, this.system);
  final String id, name, version, size;
  final bool system;
}

enum JobKind { install, uninstall, update }

class FlatpakJob {
  FlatpakJob(this.kind, this.id, this.name);
  final JobKind kind;
  final String id; // '' = update everything
  final String name;
  double progress = 0; // 0..1
  String status = 'Waiting…';
  bool running = false;
  bool done = false;
  String? error;
  Process? process;
}

/// Runs `flatpak --user` (no root, no polkit) and tracks jobs.
class FlatpakService extends ChangeNotifier {
  FlatpakService._();
  static final FlatpakService I = FlatpakService._();

  bool? available;
  bool remoteReady = false;
  Map<String, InstalledApp> installed = {};
  Map<String, String> updates = {}; // id -> new version
  final List<FlatpakJob> jobs = [];
  void Function()? onAppsChanged; // the shell rescans .desktop files

  FlatpakJob? jobFor(String id) => jobs.where((j) => j.id == id && !j.done).firstOrNull;
  bool get busy => jobs.any((j) => !j.done);

  Future<void> init() async {
    if (available != null) return;
    try {
      final r = await Process.run('flatpak', ['--version']);
      available = r.exitCode == 0;
    } catch (_) {
      available = false;
    }
    if (available!) {
      await ensureRemote();
      await refresh();
    }
    notifyListeners();
  }

  Future<void> ensureRemote() async {
    try {
      final file = File('/usr/share/nene/flathub.flatpakrepo');
      final src = file.existsSync() ? file.path : 'https://dl.flathub.org/repo/flathub.flatpakrepo';
      final r = await Process.run('flatpak', ['--user', 'remote-add', '--if-not-exists', 'flathub', src]);
      remoteReady = r.exitCode == 0;
    } catch (_) {
      remoteReady = false;
    }
  }

  Future<void> refresh() async {
    if (available != true) return;
    final m = <String, InstalledApp>{};
    for (final scope in const ['--system', '--user']) {
      try {
        final r = await Process.run(
            'flatpak', [scope, 'list', '--app', '--columns=application,name,version,size']);
        for (final l in '${r.stdout}'.split('\n')) {
          final f = l.split('\t');
          if (f.length < 4 || f[0].isEmpty) continue;
          m[f[0]] = InstalledApp(f[0], f[1], f[2], f[3], scope == '--system');
        }
      } catch (_) {}
    }
    installed = m;
    notifyListeners();
    unawaited(checkUpdates());
  }

  Future<void> checkUpdates() async {
    if (available != true) return;
    try {
      final r = await Process.run(
          'flatpak', ['--user', 'remote-ls', '--updates', '--app', '--columns=application,version']);
      final u = <String, String>{};
      for (final l in '${r.stdout}'.split('\n')) {
        final f = l.split('\t');
        if (f.isNotEmpty && f[0].isNotEmpty) u[f[0]] = f.length > 1 ? f[1] : '';
      }
      updates = u;
      notifyListeners();
    } catch (_) {}
  }

  FlatpakJob install(String id, String name) => _enqueue(FlatpakJob(JobKind.install, id, name));
  FlatpakJob uninstall(String id, String name) => _enqueue(FlatpakJob(JobKind.uninstall, id, name));
  FlatpakJob update(String id, String name) => _enqueue(FlatpakJob(JobKind.update, id, name));

  FlatpakJob _enqueue(FlatpakJob j) {
    final existing = jobFor(j.id);
    if (existing != null) return existing;
    jobs.add(j);
    notifyListeners();
    _pump();
    return j;
  }

  void cancel(FlatpakJob j) {
    if (j.running) {
      j.process?.kill();
    } else if (!j.done) {
      j
        ..done = true
        ..error = 'Cancelled';
      notifyListeners();
    }
  }

  void clearFinished() {
    jobs.removeWhere((j) => j.done);
    notifyListeners();
  }

  bool _pumping = false;

  /// One flatpak transaction at a time (they lock the installation anyway).
  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    while (true) {
      final j = jobs.where((x) => !x.done && !x.running).firstOrNull;
      if (j == null) break;
      await _run(j);
    }
    _pumping = false;
  }

  static final _pct = RegExp(r'(\d{1,3})%');
  static final _step = RegExp(r'(Installing|Updating|Uninstalling|Downloading)\s+(\d+)/(\d+)');

  Future<void> _run(FlatpakJob j) async {
    j.running = true;
    j.status = 'Starting…';
    notifyListeners();
    if (!remoteReady) await ensureRemote();
    final args = switch (j.kind) {
      JobKind.install => ['--user', 'install', '-y', '--noninteractive', 'flathub', j.id],
      JobKind.uninstall => ['--user', 'uninstall', '-y', '--noninteractive', j.id],
      JobKind.update => ['--user', 'update', '-y', '--noninteractive', if (j.id.isNotEmpty) j.id],
    };
    final err = StringBuffer();
    try {
      final p = await Process.start('flatpak', args, environment: {'LC_ALL': 'C.UTF-8'});
      j.process = p;
      var step = 1, steps = 1;
      void onText(String chunk) {
        for (final line in chunk.split(RegExp(r'[\r\n]'))) {
          if (line.trim().isEmpty) continue;
          final s = _step.firstMatch(line);
          if (s != null) {
            step = int.parse(s.group(2)!);
            steps = int.parse(s.group(3)!).clamp(1, 1000);
          }
          final pm = _pct.allMatches(line).lastOrNull;
          if (pm != null) {
            final pct = int.parse(pm.group(1)!).clamp(0, 100) / 100;
            j.progress = ((step - 1) + pct) / steps;
          }
          j.status = switch (j.kind) {
            JobKind.install => steps > 1 ? 'Installing ($step of $steps)…' : 'Installing…',
            JobKind.uninstall => 'Removing…',
            JobKind.update => steps > 1 ? 'Updating ($step of $steps)…' : 'Updating…',
          };
        }
        notifyListeners();
      }

      final a = p.stdout.transform(const Utf8Decoder(allowMalformed: true)).listen(onText).asFuture<void>();
      final b = p.stderr.transform(const Utf8Decoder(allowMalformed: true)).listen((t) {
        err.write(t);
        onText(t);
      }).asFuture<void>();
      final code = await p.exitCode;
      await Future.wait([a, b]).catchError((_) => <void>[]);
      if (code != 0) {
        final msg = err.toString().split('\n').map((l) => l.trim()).where((l) => l.startsWith('error:')).lastOrNull;
        j.error = msg?.replaceFirst('error: ', '') ?? (code < 0 ? 'Cancelled' : 'flatpak exited with code $code');
      }
    } catch (e) {
      j.error = '$e';
    }
    j
      ..running = false
      ..done = true
      ..progress = j.error == null ? 1 : j.progress
      ..status = j.error == null
          ? switch (j.kind) {
              JobKind.install => 'Installed',
              JobKind.uninstall => 'Removed',
              JobKind.update => 'Up to date',
            }
          : 'Failed';
    notifyListeners();
    await refresh();
    onAppsChanged?.call();
  }
}

String formatBytes(int b) {
  if (b <= 0) return '—';
  const u = ['B', 'KB', 'MB', 'GB'];
  var v = b.toDouble();
  var i = 0;
  while (v >= 1000 && i < u.length - 1) {
    v /= 1000;
    i++;
  }
  return '${v.toStringAsFixed(v >= 100 || i == 0 ? 0 : 1)} ${u[i]}';
}

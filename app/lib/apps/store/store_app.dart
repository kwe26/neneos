import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/atl.dart';
import '../../core/os.dart';
import '../../wm/wm.dart';
import '../settings/common.dart' show confirm;
import 'fdroid.dart';
import 'flathub.dart';

part 'android_store.dart';

/// One screen in the Store's navigation stack.
sealed class _Route {
  const _Route();
}

class _Discover extends _Route {
  const _Discover();
}

class _Category extends _Route {
  const _Category(this.id);
  final String id;
}

class _Search extends _Route {
  const _Search(this.query);
  final String query;
}

class _Installed extends _Route {
  const _Installed();
}

class _Updates extends _Route {
  const _Updates();
}

class _Details extends _Route {
  const _Details(this.app);
  final StoreApp app;
}

/// NeneOS Store: browse Flathub and install apps with Flatpak (per user).
class StoreAppView extends StatefulWidget {
  const StoreAppView({super.key, required this.window});
  final WinEntry window;

  @override
  State<StoreAppView> createState() => _StoreState();
}

class _StoreState extends State<StoreAppView> {
  final fp = FlatpakService.I;
  final hub = Flathub.I;
  final List<_Route> _stack = [const _Discover()];
  final _searchCtl = TextEditingController();
  Timer? _searchDebounce;

  _Route get route => _stack.last;

  @override
  void initState() {
    super.initState();
    fp.onAppsChanged = () => NeneOS.I.apps.scanLinux();
    fp.init();
    final args = widget.window.args;
    final id = args?['app'] as String?;
    if (args?['section'] == 'android') {
      _stack
        ..clear()
        ..add(const _Android());
    } else if (id != null) {
      _stack.add(_Details(StoreApp(id: id, name: id, summary: '')));
    }
  }

  @override
  void dispose() {
    _searchCtl.dispose();
    _searchDebounce?.cancel();
    super.dispose();
  }

  void _push(_Route r) => setState(() => _stack.add(r));

  void _root(_Route r) => setState(() {
        _stack
          ..clear()
          ..add(r);
        if (r is! _Search && r is! _DroidSearch) _searchCtl.clear();
      });

  void _back() {
    if (_stack.length > 1) setState(() => _stack.removeLast());
  }

  void _onSearch(String q) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      final t = q.trim();
      if (t.isEmpty) {
        if (route is _Search) _root(const _Discover());
        if (route is _DroidSearch) _root(const _Android());
      } else {
        final android = _isAndroidRoute(_stack.first);
        setState(() {
          _stack.removeWhere((r) => r is _Search || r is _DroidSearch);
          _stack.add(android ? _DroidSearch(t) : _Search(t));
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([fp, FDroid.I]),
      builder: (context, _) => Row(children: [
        _nav(scheme),
        VerticalDivider(width: 1, color: scheme.outlineVariant.withValues(alpha: 0.5)),
        Expanded(
          child: Column(children: [
            _topBar(scheme),
            if (fp.available == false && !_isAndroidRoute(_stack.first))
              _banner(scheme, Icons.error_outline, 'Flatpak is not installed on this system, so apps can be browsed but not installed.'),
            Expanded(child: _body()),
            _jobsBar(scheme),
          ]),
        ),
      ]),
    );
  }

  Widget _nav(ColorScheme scheme) {
    Widget item(IconData icon, String label, _Route r, bool active, {int badge = 0}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
          child: Material(
            color: active ? scheme.primary.withValues(alpha: 0.14) : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _root(r),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(children: [
                  Icon(icon, size: 18, color: active ? scheme.primary : scheme.onSurfaceVariant),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Text(label,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, fontWeight: active ? FontWeight.w600 : null))),
                  if (badge > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(9)),
                      child: Text('$badge', style: TextStyle(fontSize: 11, color: scheme.onPrimary)),
                    ),
                ]),
              ),
            ),
          ),
        );
    final root = _stack.first;
    const catIcons = {
      'AudioVideo': Icons.music_video_outlined,
      'Development': Icons.code,
      'Education': Icons.school_outlined,
      'Game': Icons.sports_esports_outlined,
      'Graphics': Icons.brush_outlined,
      'Network': Icons.public,
      'Office': Icons.work_outline,
      'Science': Icons.science_outlined,
      'System': Icons.settings_suggest_outlined,
      'Utility': Icons.handyman_outlined,
    };
    return SizedBox(
      width: 210,
      child: ListView(padding: const EdgeInsets.symmetric(vertical: 10), children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 2, 8, 10),
          child: Row(children: [
            Icon(Icons.storefront_rounded, color: scheme.primary),
            const SizedBox(width: 8),
            Text('Store', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(width: 6),
            Text(AtlService.I.available ? 'Flathub · F-Droid' : 'Flathub', style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
          ]),
        ),
        item(Icons.explore_outlined, 'Discover', const _Discover(), root is _Discover),
        item(Icons.download_done_outlined, 'Installed', const _Installed(), root is _Installed,
            badge: fp.installed.values.where((a) => !a.system).length),
        item(Icons.system_update_alt, 'Updates', const _Updates(), root is _Updates, badge: fp.updates.length),
        if (AtlService.I.available) item(Icons.android, 'Android apps', const _Android(), root is _Android),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 8, 4),
          child: Text('CATEGORIES',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: scheme.onSurfaceVariant, letterSpacing: .4)),
        ),
        for (final e in Flathub.categories.entries)
          item(catIcons[e.key] ?? Icons.apps, e.value, _Category(e.key), root is _Category && root.id == e.key),
      ]),
    );
  }

  Widget _topBar(ColorScheme scheme) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 12, 8),
        child: Row(children: [
          IconButton(
            tooltip: 'Back',
            onPressed: _stack.length > 1 ? _back : null,
            icon: const Icon(Icons.arrow_back),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: SizedBox(
              height: 38,
              child: TextField(
                controller: _searchCtl,
                onChanged: _onSearch,
                onSubmitted: _onSearch,
                style: const TextStyle(fontSize: 14),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: _isAndroidRoute(_stack.first) ? 'Search Android apps (F-Droid)' : 'Search Flathub',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: _searchCtl.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            _searchCtl.clear();
                            _onSearch('');
                          },
                        ),
                  filled: true,
                  fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                ),
              ),
            ),
          ),
        ]),
      );

  Widget _banner(ColorScheme scheme, IconData icon, String text) => Container(
        width: double.infinity,
        color: scheme.errorContainer.withValues(alpha: 0.5),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(children: [
          Icon(icon, size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(color: scheme.onErrorContainer))),
        ]),
      );

  Widget _body() {
    final r = route;
    return switch (r) {
      _Discover() => _DiscoverView(onOpen: (a) => _push(_Details(a)), onCategory: (c) => _root(_Category(c))),
      _Category(:final id) => _GridLoader(
          key: ValueKey('cat$id'),
          title: Flathub.categories[id] ?? id,
          load: () => hub.category(id),
          onOpen: (a) => _push(_Details(a)),
        ),
      _Search(:final query) => _GridLoader(
          key: ValueKey('q$query'),
          title: 'Results for “$query”',
          load: () => hub.search(query),
          onOpen: (a) => _push(_Details(a)),
        ),
      _Installed() => _InstalledView(onOpen: (id, name) => _push(_Details(StoreApp(id: id, name: name, summary: '')))),
      _Updates() => _UpdatesView(),
      _Details(:final app) => _DetailsView(key: ValueKey(app.id), app: app),
      _Android(:final category) => _AndroidView(
          key: ValueKey('droid$category'),
          category: category,
          onOpen: (a) => _push(_DroidDetails(a)),
          onCategory: (c) => _root(_Android(c)),
        ),
      _DroidSearch(:final query) =>
        _DroidSearchView(key: ValueKey('dq$query'), query: query, onOpen: (a) => _push(_DroidDetails(a))),
      _DroidDetails(:final app) => _DroidDetailsView(key: ValueKey('dd${app.id}'), app: app),
    };
  }

  Widget _jobsBar(ColorScheme scheme) {
    final droid = FDroid.I.jobs.values.where((j) => !j.done).toList();
    if (droid.isNotEmpty) {
      final j = droid.first;
      return Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4))),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(children: [
          Icon(Icons.android, size: 18, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text('${j.app.name} — ${j.status}${droid.length > 1 ? '  (+${droid.length - 1} more)' : ''}',
                  overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
              const SizedBox(height: 5),
              LinearProgressIndicator(
                  value: j.status == 'Downloading' && j.progress > 0 ? j.progress : null,
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(2)),
            ]),
          ),
        ]),
      );
    }
    final active = fp.jobs.where((j) => !j.done).toList();
    final failed = fp.jobs.where((j) => j.done && j.error != null && j.error != 'Cancelled').toList();
    if (active.isEmpty && failed.isEmpty) return const SizedBox.shrink();
    final j = active.isNotEmpty ? active.first : failed.last;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4))),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(children: [
        Icon(j.error != null ? Icons.error_outline : Icons.downloading, size: 18, color: j.error != null ? scheme.error : scheme.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(
              j.error != null ? '${j.name}: ${j.error}' : '${j.name} — ${j.status}${active.length > 1 ? '  (+${active.length - 1} queued)' : ''}',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
            if (j.error == null) ...[
              const SizedBox(height: 5),
              LinearProgressIndicator(value: j.progress > 0 ? j.progress : null, minHeight: 4, borderRadius: BorderRadius.circular(2)),
            ],
          ]),
        ),
        const SizedBox(width: 10),
        if (j.error == null)
          TextButton(onPressed: () => fp.cancel(j), child: const Text('Cancel'))
        else
          TextButton(onPressed: fp.clearFinished, child: const Text('Dismiss')),
      ]),
    );
  }
}

// ---------------------------------------------------------------- shared pieces

class _AppIcon extends StatelessWidget {
  const _AppIcon(this.url, {this.size = 56});
  final String? url;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(size * 0.22)),
      child: Icon(Icons.apps, size: size * 0.55, color: scheme.onSurfaceVariant),
    );
    if (url == null || url!.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.18),
      child: Image.network(
        url!,
        width: size,
        height: size,
        fit: BoxFit.contain,
        cacheWidth: (size * 2).round(),
        errorBuilder: (_, _, _) => fallback,
        loadingBuilder: (_, child, p) => p == null ? child : SizedBox(width: size, height: size),
      ),
    );
  }
}

/// Install / Open / Remove button that follows the job queue.
class _ActionButton extends StatelessWidget {
  const _ActionButton({required this.id, required this.name, this.large = false});
  final String id, name;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final fp = FlatpakService.I;
    final job = fp.jobFor(id);
    final inst = fp.installed[id];
    final style = large ? null : FilledButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 14));
    if (job != null) {
      return SizedBox(
        width: large ? 160 : 92,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          LinearProgressIndicator(value: job.progress > 0 ? job.progress : null, minHeight: 5, borderRadius: BorderRadius.circular(3)),
          const SizedBox(height: 4),
          Text(job.running ? '${(job.progress * 100).round()}%' : 'Queued',
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 11)),
        ]),
      );
    }
    if (inst != null) {
      return Row(mainAxisSize: MainAxisSize.min, children: [
        if (large && !inst.system)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: OutlinedButton(onPressed: () => _confirmRemove(context, id, name), child: const Text('Remove')),
          ),
        if (large && fp.updates.containsKey(id) && !inst.system)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: OutlinedButton(onPressed: () => fp.update(id, name), child: const Text('Update')),
          ),
        FilledButton.tonal(style: style, onPressed: () => launchFlatpak(id, name), child: const Text('Open')),
      ]);
    }
    return FilledButton(
      style: style,
      onPressed: fp.available == true ? () => fp.install(id, name) : null,
      child: const Text('Install'),
    );
  }
}

Future<void> _confirmRemove(BuildContext context, String id, String name) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text('Remove $name?'),
      content: const Text('The app is removed; its settings in ~/.var/app stay unless you delete them.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
      ],
    ),
  );
  if (ok == true) FlatpakService.I.uninstall(id, name);
}

/// Start an installed Flatpak through its .desktop entry when there is one,
/// so it gets the right icon and window matching in the shell.
void launchFlatpak(String id, String name) {
  final os = NeneOS.I;
  final la = os.apps.linux.where((a) => a.flatpakId == id || a.id == id).firstOrNull;
  if (la != null) {
    os.launchLinux(la);
  } else {
    os.launchCommand('flatpak run $id', name);
  }
}

class _AppCard extends StatelessWidget {
  const _AppCard(this.app, {required this.onOpen});
  final StoreApp app;
  final void Function(StoreApp) onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => onOpen(app),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            _AppIcon(app.icon, size: 52),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                Row(children: [
                  Flexible(
                    child: Text(app.name,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                  if (app.verified) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.verified, size: 14, color: scheme.primary),
                  ],
                ]),
                const SizedBox(height: 3),
                Text(app.summary,
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              ]),
            ),
            const SizedBox(width: 8),
            _ActionButton(id: app.id, name: app.name),
          ]),
        ),
      ),
    );
  }
}

Widget _grid(List<StoreApp> apps, void Function(StoreApp) onOpen, {bool shrink = false}) => LayoutBuilder(
      builder: (context, c) {
        final cols = (c.maxWidth / 330).floor().clamp(1, 4);
        return GridView.builder(
          shrinkWrap: shrink,
          physics: shrink ? const NeverScrollableScrollPhysics() : null,
          padding: shrink ? EdgeInsets.zero : const EdgeInsets.fromLTRB(16, 4, 16, 16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols, mainAxisExtent: 86, crossAxisSpacing: 10, mainAxisSpacing: 10),
          itemCount: apps.length,
          itemBuilder: (_, i) => _AppCard(apps[i], onOpen: onOpen),
        );
      },
    );

Widget _errorView(BuildContext context, Object e, VoidCallback retry) => Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.cloud_off, size: 52, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(height: 10),
        const Text('Can’t reach Flathub'),
        const SizedBox(height: 4),
        Text('Check your network connection. ($e)'.replaceAll('Exception: ', ''),
            textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        const SizedBox(height: 12),
        FilledButton.tonal(onPressed: retry, child: const Text('Try again')),
      ]),
    );

// ---------------------------------------------------------------- views

class _DiscoverView extends StatefulWidget {
  const _DiscoverView({required this.onOpen, required this.onCategory});
  final void Function(StoreApp) onOpen;
  final void Function(String) onCategory;

  @override
  State<_DiscoverView> createState() => _DiscoverViewState();
}

class _DiscoverViewState extends State<_DiscoverView> {
  late Future<List<List<StoreApp>>> _f = _load();

  Future<List<List<StoreApp>>> _load() => Future.wait([
        Flathub.I.collection('popular', perPage: 12),
        Flathub.I.collection('trending', perPage: 8),
        Flathub.I.collection('recently-updated', perPage: 8),
      ]);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FutureBuilder<List<List<StoreApp>>>(
      future: _f,
      builder: (context, snap) {
        if (snap.hasError) return _errorView(context, snap.error!, () => setState(() => _f = _load()));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final [popular, trending, updated] = snap.data!;
        final hero = popular.isNotEmpty ? popular.first : null;
        Widget section(String t) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 10),
              child: Text(t, style: Theme.of(context).textTheme.titleMedium),
            );
        return ListView(padding: const EdgeInsets.only(bottom: 16), children: [
          if (hero != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Material(
                borderRadius: BorderRadius.circular(18),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => widget.onOpen(hero),
                  child: Container(
                    padding: const EdgeInsets.all(22),
                    // solid: gradients band under software GL in VMs
                    color: scheme.primaryContainer,
                    child: Row(children: [
                      _AppIcon(hero.icon, size: 96),
                      const SizedBox(width: 22),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('MOST POPULAR', style: TextStyle(fontSize: 11, letterSpacing: 1, color: scheme.onPrimaryContainer)),
                          const SizedBox(height: 4),
                          Text(hero.name, style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: scheme.onPrimaryContainer)),
                          const SizedBox(height: 4),
                          Text(hero.summary, style: TextStyle(color: scheme.onPrimaryContainer)),
                          const SizedBox(height: 12),
                          _ActionButton(id: hero.id, name: hero.name),
                        ]),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          section('Popular'),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: _grid(popular.skip(1).toList(), widget.onOpen, shrink: true)),
          section('Trending'),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: _grid(trending, widget.onOpen, shrink: true)),
          section('New & updated'),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: _grid(updated, widget.onOpen, shrink: true)),
          section('Categories'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              for (final e in Flathub.categories.entries)
                ActionChip(label: Text(e.value), onPressed: () => widget.onCategory(e.key)),
            ]),
          ),
        ]);
      },
    );
  }
}

class _GridLoader extends StatefulWidget {
  const _GridLoader({super.key, required this.title, required this.load, required this.onOpen});
  final String title;
  final Future<List<StoreApp>> Function() load;
  final void Function(StoreApp) onOpen;

  @override
  State<_GridLoader> createState() => _GridLoaderState();
}

class _GridLoaderState extends State<_GridLoader> {
  late Future<List<StoreApp>> _f = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder<List<StoreApp>>(
        future: _f,
        builder: (context, snap) {
          if (snap.hasError) return _errorView(context, snap.error!, () => setState(() => _f = widget.load()));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final apps = snap.data!;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: Text('${widget.title}  ·  ${apps.length}', style: Theme.of(context).textTheme.titleMedium),
            ),
            Expanded(
              child: apps.isEmpty ? const Center(child: Text('Nothing found')) : _grid(apps, widget.onOpen),
            ),
          ]);
        },
      );
}

class _DetailsView extends StatefulWidget {
  const _DetailsView({super.key, required this.app});
  final StoreApp app;

  @override
  State<_DetailsView> createState() => _DetailsViewState();
}

class _DetailsViewState extends State<_DetailsView> {
  late Future<StoreDetails> _f = Flathub.I.details(widget.app.id);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return FutureBuilder<StoreDetails>(
      future: _f,
      builder: (context, snap) {
        if (snap.hasError) return _errorView(context, snap.error!, () => setState(() => _f = Flathub.I.details(widget.app.id)));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final d = snap.data!;
        final a = d.app;
        final inst = FlatpakService.I.installed[a.id];
        Widget fact(IconData i, String k, String v) => Container(
              width: 170,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: scheme.surfaceContainerLow, borderRadius: BorderRadius.circular(12)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(i, size: 18, color: scheme.primary),
                const SizedBox(height: 6),
                Text(v, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(k, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              ]),
            );
        return ListView(padding: const EdgeInsets.fromLTRB(20, 4, 20, 24), children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _AppIcon(a.icon ?? widget.app.icon, size: 112),
            const SizedBox(width: 20),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a.name, style: tt.headlineSmall),
                const SizedBox(height: 2),
                Row(children: [
                  Flexible(child: Text(a.developer.isEmpty ? a.id : a.developer, style: TextStyle(color: scheme.onSurfaceVariant))),
                  if (a.verified) ...[
                    const SizedBox(width: 6),
                    Icon(Icons.verified, size: 16, color: scheme.primary),
                    const SizedBox(width: 3),
                    Text('Verified', style: TextStyle(fontSize: 12, color: scheme.primary)),
                  ],
                ]),
                const SizedBox(height: 8),
                Text(a.summary),
                const SizedBox(height: 14),
                ListenableBuilder(
                  listenable: FlatpakService.I,
                  builder: (_, _) => _ActionButton(id: a.id, name: a.name, large: true),
                ),
                if (inst?.system == true) ...[
                  const SizedBox(height: 6),
                  Text('Installed for all users', style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
                ],
              ]),
            ),
          ]),
          if (d.screenshots.isNotEmpty) ...[
            const SizedBox(height: 22),
            SizedBox(
              height: 260,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: d.screenshots.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (_, i) => ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.network(
                    d.screenshots[i].url,
                    height: 260,
                    fit: BoxFit.contain,
                    cacheHeight: 520,
                    errorBuilder: (_, _, _) => Container(
                      width: 400,
                      color: scheme.surfaceContainerLow,
                      child: const Icon(Icons.broken_image_outlined),
                    ),
                    loadingBuilder: (_, child, p) => p == null
                        ? child
                        : Container(width: 460, color: scheme.surfaceContainerLow, child: const Center(child: CircularProgressIndicator())),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 20),
          Wrap(spacing: 10, runSpacing: 10, children: [
            if (d.version.isNotEmpty)
              fact(Icons.new_releases_outlined, d.releaseDate == null ? 'Version' : 'Version · ${_date(d.releaseDate!)}', d.version),
            fact(Icons.download_outlined, 'Download size', formatBytes(d.downloadSize)),
            fact(Icons.sd_storage_outlined, 'Installed size', formatBytes(d.installedSize)),
            fact(d.free ? Icons.lock_open : Icons.lock_outline, d.free ? 'Free software' : 'Proprietary', d.license.isEmpty ? 'Unknown' : d.license),
          ]),
          const SizedBox(height: 20),
          Text('About', style: tt.titleMedium),
          const SizedBox(height: 8),
          SelectableText(d.description.isEmpty ? a.summary : d.description, style: const TextStyle(height: 1.45)),
          if (d.releaseNotes.isNotEmpty) ...[
            const SizedBox(height: 20),
            Text("What's new in ${d.version}", style: tt.titleMedium),
            const SizedBox(height: 8),
            Text(d.releaseNotes, style: const TextStyle(height: 1.45)),
          ],
          const SizedBox(height: 20),
          Wrap(spacing: 8, children: [
            if (d.homepage != null)
              ActionChip(
                avatar: const Icon(Icons.public, size: 16),
                label: const Text('Website'),
                onPressed: () => NeneOS.I.openUrl(d.homepage!),
              ),
            ActionChip(
              avatar: const Icon(Icons.storefront_outlined, size: 16),
              label: const Text('View on Flathub'),
              onPressed: () => NeneOS.I.openUrl('https://flathub.org/apps/${a.id}'),
            ),
          ]),
          const SizedBox(height: 10),
          Text(a.id, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        ]);
      },
    );
  }

  static String _date(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

class _InstalledView extends StatelessWidget {
  const _InstalledView({required this.onOpen});
  final void Function(String id, String name) onOpen;

  @override
  Widget build(BuildContext context) {
    final fp = FlatpakService.I;
    final scheme = Theme.of(context).colorScheme;
    final list = fp.installed.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (fp.available != true) return const Center(child: Text('Flatpak is not available'));
    if (list.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.inventory_2_outlined, size: 52, color: scheme.onSurfaceVariant),
          const SizedBox(height: 10),
          const Text('No Flatpak apps installed yet'),
        ]),
      );
    }
    return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), children: [
      Text('Installed · ${list.length}', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 8),
      for (final a in list)
        Card(
          elevation: 0,
          color: scheme.surfaceContainerLow,
          child: ListTile(
            leading: _LocalIcon(a.id),
            title: Text(a.name),
            subtitle: Text('${a.version.isEmpty ? '' : 'Version ${a.version} · '}${a.size}${a.system ? ' · all users' : ''}'),
            onTap: () => onOpen(a.id, a.name),
            trailing: _ActionButton(id: a.id, name: a.name),
          ),
        ),
    ]);
  }
}

/// Icon of an installed Flatpak, from the scanned .desktop entry.
class _LocalIcon extends StatelessWidget {
  const _LocalIcon(this.id);
  final String id;

  @override
  Widget build(BuildContext context) {
    final la = NeneOS.I.apps.linux.where((a) => a.flatpakId == id || a.id == id).firstOrNull;
    final path = la?.iconPath;
    if (path != null && path.endsWith('.png')) {
      return Image.file(File(path), width: 40, height: 40, errorBuilder: (_, _, _) => const Icon(Icons.apps, size: 40));
    }
    return const Icon(Icons.apps, size: 40);
  }
}

class _UpdatesView extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final fp = FlatpakService.I;
    final scheme = Theme.of(context).colorScheme;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 16), children: [
      Row(children: [
        Expanded(child: Text('Updates · ${fp.updates.length}', style: Theme.of(context).textTheme.titleMedium)),
        TextButton.icon(onPressed: fp.checkUpdates, icon: const Icon(Icons.refresh, size: 18), label: const Text('Check')),
        const SizedBox(width: 6),
        FilledButton(
          onPressed: fp.updates.isEmpty || fp.busy ? null : () => fp.update('', 'All apps'),
          child: const Text('Update all'),
        ),
      ]),
      const SizedBox(height: 8),
      if (fp.updates.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 60),
          child: Column(children: [
            Icon(Icons.check_circle_outline, size: 52, color: scheme.primary),
            const SizedBox(height: 10),
            const Text('Everything is up to date'),
          ]),
        ),
      for (final e in fp.updates.entries)
        Card(
          elevation: 0,
          color: scheme.surfaceContainerLow,
          child: ListTile(
            leading: _LocalIcon(e.key),
            title: Text(fp.installed[e.key]?.name ?? e.key),
            subtitle: Text('${fp.installed[e.key]?.version ?? ''} → ${e.value}'),
            trailing: fp.jobFor(e.key) != null
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : FilledButton.tonal(
                    onPressed: () => fp.update(e.key, fp.installed[e.key]?.name ?? e.key), child: const Text('Update')),
          ),
        ),
    ]);
  }
}

part of 'store_app.dart';

// ---------------------------------------------------------------- Android (F-Droid)

class _Android extends _Route {
  const _Android([this.category]);
  final String? category;
}

class _DroidSearch extends _Route {
  const _DroidSearch(this.query);
  final String query;
}

class _DroidDetails extends _Route {
  const _DroidDetails(this.app);
  final DroidApp app;
}

/// Is this route part of the Store's Android section?
bool _isAndroidRoute(_Route r) => r is _Android || r is _DroidSearch || r is _DroidDetails;

String _size(int b) => b >= 1 << 20 ? '${(b / (1 << 20)).toStringAsFixed(1)} MB' : '${(b / 1024).round()} KB';

String _date(int ms) {
  if (ms <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${m[d.month - 1]} ${d.year}';
}

/// Install / Open for an F-Droid app, following its download and install.
class _DroidAction extends StatelessWidget {
  const _DroidAction(this.app, {this.large = false});
  final DroidApp app;
  final bool large;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([FDroid.I, AtlService.I]),
        builder: (context, _) {
          final fd = FDroid.I;
          final style = large
              ? null
              : FilledButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 14));
          final job = fd.jobFor(app.id);
          if (job != null) {
            return SizedBox(
              width: large ? 160 : 92,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                LinearProgressIndicator(
                    value: job.status == 'Downloading' && job.progress > 0 ? job.progress : null,
                    minHeight: 5,
                    borderRadius: BorderRadius.circular(3)),
                const SizedBox(height: 4),
                Text(job.status == 'Downloading' ? '${(job.progress * 100).round()}%' : job.status,
                    textAlign: TextAlign.center, style: const TextStyle(fontSize: 11)),
              ]),
            );
          }
          final installed = AtlService.I.apps.where((a) => a.package == app.id).firstOrNull;
          if (installed != null) {
            return Row(mainAxisSize: MainAxisSize.min, children: [
              if (large)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: OutlinedButton(
                    onPressed: () async {
                      final ok = await confirm(context, 'Uninstall ${installed.name}?', 'The app and its data are removed.',
                          ok: 'Uninstall', danger: true);
                      if (ok) AtlService.I.uninstall(installed);
                    },
                    child: const Text('Uninstall'),
                  ),
                ),
              FilledButton.tonal(style: style, onPressed: () => AtlService.I.launch(installed), child: const Text('Open')),
            ]);
          }
          return FilledButton(
            style: style,
            onPressed: AtlService.I.available ? () => fd.install(app) : null,
            child: const Text('Install'),
          );
        },
      );
}

class _DroidIcon extends StatelessWidget {
  const _DroidIcon(this.app, {this.size = 52});
  final DroidApp app;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: const Color(0xFF3DDC84).withValues(alpha: 0.18), borderRadius: BorderRadius.circular(size * 0.22)),
      child: Icon(Icons.android, size: size * 0.55, color: scheme.onSurfaceVariant),
    );
    if (app.icon.isEmpty) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.18),
      child: Image.network(
        app.icon,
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

class _DroidCard extends StatelessWidget {
  const _DroidCard(this.app, {required this.onOpen});
  final DroidApp app;
  final void Function(DroidApp) onOpen;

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
            _DroidIcon(app),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                Text(app.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text(app.summary,
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              ]),
            ),
            const SizedBox(width: 8),
            _DroidAction(app),
          ]),
        ),
      ),
    );
  }
}

Widget _droidGrid(List<DroidApp> apps, void Function(DroidApp) onOpen) => LayoutBuilder(
      builder: (context, c) {
        final cols = (c.maxWidth / 330).floor().clamp(1, 4);
        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols, mainAxisExtent: 86, crossAxisSpacing: 10, mainAxisSpacing: 10),
          itemCount: apps.length,
          itemBuilder: (_, i) => _DroidCard(apps[i], onOpen: onOpen),
        );
      },
    );

/// Waits for the catalogue, then shows [child]; or explains what's wrong.
class _CatalogueGate extends StatefulWidget {
  const _CatalogueGate({required this.child});
  final Widget Function() child;

  @override
  State<_CatalogueGate> createState() => _CatalogueGateState();
}

class _CatalogueGateState extends State<_CatalogueGate> {
  @override
  void initState() {
    super.initState();
    FDroid.I.ensureLoaded();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: FDroid.I,
        builder: (context, _) {
          final fd = FDroid.I;
          final scheme = Theme.of(context).colorScheme;
          if (!AtlService.I.available) {
            return Center(
              child: Text('Android support isn’t included in this image.', style: TextStyle(color: scheme.onSurfaceVariant)),
            );
          }
          if (fd.apps.isEmpty) {
            if (fd.loading || fd.refreshing) {
              return Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 12),
                  Text(fd.refreshing ? 'Fetching F-Droid’s catalogue…' : 'Loading Android apps…'),
                ]),
              );
            }
            return Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.cloud_off, size: 52, color: scheme.onSurfaceVariant),
                const SizedBox(height: 10),
                const Text('No Android app catalogue yet'),
                const SizedBox(height: 12),
                FilledButton.tonal(onPressed: fd.refresh, child: const Text('Get it from F-Droid')),
              ]),
            );
          }
          return widget.child();
        },
      );
}

class _AndroidView extends StatelessWidget {
  const _AndroidView({super.key, this.category, required this.onOpen, required this.onCategory});
  final String? category;
  final void Function(DroidApp) onOpen;
  final void Function(String?) onCategory;

  @override
  Widget build(BuildContext context) => _CatalogueGate(child: () {
        final fd = FDroid.I;
        final scheme = Theme.of(context).colorScheme;
        final list = category == null ? fd.apps : fd.inCategory(category!);
        final date = fd.catalogueDate;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(color: const Color(0xFF3DDC84).withValues(alpha: 0.14), borderRadius: BorderRadius.circular(16)),
              child: Row(children: [
                const Icon(Icons.android, size: 40, color: Color(0xFF3DDC84)),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Android apps from F-Droid', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 2),
                    Text(
                      '${fd.apps.length} free and open-source apps that can run on NeneOS. They run with Android '
                      'Translation Layer, which doesn’t support every app yet.',
                      style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                    ),
                  ]),
                ),
                const SizedBox(width: 10),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  fd.refreshing
                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                      : IconButton(tooltip: 'Refresh catalogue', onPressed: fd.refresh, icon: const Icon(Icons.refresh)),
                  if (date != null) Text('Updated ${_date(date.millisecondsSinceEpoch)}', style: const TextStyle(fontSize: 11)),
                ]),
              ]),
            ),
          ),
          SizedBox(
            height: 52,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(16, 10, 16, 6), children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(label: const Text('All'), selected: category == null, onSelected: (_) => onCategory(null)),
              ),
              for (final c in fd.categories)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(label: Text(c), selected: category == c, onSelected: (_) => onCategory(c)),
                ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text('${category ?? 'Recently updated'}  ·  ${list.length}', style: Theme.of(context).textTheme.titleSmall),
          ),
          Expanded(child: _droidGrid(list, onOpen)),
        ]);
      });
}

class _DroidSearchView extends StatelessWidget {
  const _DroidSearchView({super.key, required this.query, required this.onOpen});
  final String query;
  final void Function(DroidApp) onOpen;

  @override
  Widget build(BuildContext context) => _CatalogueGate(child: () {
        final hits = FDroid.I.search(query);
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Text('Android apps for “$query”  ·  ${hits.length}', style: Theme.of(context).textTheme.titleMedium),
          ),
          Expanded(child: hits.isEmpty ? const Center(child: Text('Nothing found')) : _droidGrid(hits, onOpen)),
        ]);
      });
}

class _DroidDetailsView extends StatelessWidget {
  const _DroidDetailsView({super.key, required this.app});
  final DroidApp app;

  static const _antiFeatureText = {
    'Ads': 'shows advertising',
    'Tracking': 'tracks or reports your activity',
    'NonFreeNet': 'uses a non-free network service',
    'NonFreeAdd': 'promotes non-free add-ons',
    'NonFreeDep': 'needs other non-free apps',
    'NSFW': 'contains content not suitable for work',
    'UpstreamNonFree': 'its upstream source is not fully free',
    'NonFreeAssets': 'contains non-free media',
    'KnownVuln': 'has a known security vulnerability',
    'DisabledAlgorithm': 'is signed with a weak algorithm',
    'NoSourceSince': 'its source code is no longer available',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    Widget fact(String label, String value) => Padding(
          padding: const EdgeInsets.only(right: 28, bottom: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
            const SizedBox(height: 2),
            Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
          ]),
        );
    return ListView(padding: const EdgeInsets.fromLTRB(24, 8, 24, 24), children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _DroidIcon(app, size: 96),
        const SizedBox(width: 20),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(app.name, style: theme.textTheme.headlineSmall),
            if (app.author.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(app.author, style: TextStyle(color: scheme.onSurfaceVariant)),
              ),
            const SizedBox(height: 6),
            Text(app.summary),
            const SizedBox(height: 14),
            Row(children: [
              _DroidAction(app, large: true),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: const Color(0xFF3DDC84).withValues(alpha: 0.18), borderRadius: BorderRadius.circular(6)),
                child: const Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.android, size: 14),
                  SizedBox(width: 4),
                  Text('Android · F-Droid', style: TextStyle(fontSize: 11)),
                ]),
              ),
            ]),
          ]),
        ),
      ]),
      const SizedBox(height: 22),
      Wrap(children: [
        if (app.version.isNotEmpty) fact('Version', app.version),
        if (app.size > 0) fact('Download', _size(app.size)),
        if (app.license.isNotEmpty) fact('License', app.license),
        if (app.updated > 0) fact('Updated', _date(app.updated)),
        fact('Code', app.x86Only32 ? 'Java + 32-bit x86 native' : app.native ? 'Java + x86-64 native' : 'Java / Kotlin'),
      ]),
      if (app.x86Only32)
        Container(
          margin: const EdgeInsets.only(top: 6, bottom: 6),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: scheme.errorContainer.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(12)),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.memory, color: scheme.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'This app’s native code is only 32-bit x86. NeneOS runs 64-bit Android code, so the parts that need it '
                'won’t load; the app may still start.',
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          ]),
        ),
      if (app.antiFeatures.isNotEmpty)
        Container(
          margin: const EdgeInsets.only(top: 6, bottom: 6),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: scheme.errorContainer.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(12)),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.warning_amber_rounded, color: scheme.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'This app ${app.antiFeatures.map((a) => _antiFeatureText[a] ?? a).join(', ')}.',
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          ]),
        ),
      Container(
        margin: const EdgeInsets.only(top: 6, bottom: 14),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: scheme.surfaceContainerLow, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          Icon(Icons.info_outline, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Runs with Android Translation Layer, as a normal NeneOS window. Not every Android app works yet; '
              'if this one closes right away, it needs parts of Android that aren’t implemented.',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
        ]),
      ),
      if (app.desc.isNotEmpty) ...[
        Text('About', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        SelectableText(app.desc, style: const TextStyle(height: 1.45)),
      ],
      const SizedBox(height: 14),
      Wrap(spacing: 8, children: [
        if (app.web.isNotEmpty)
          OutlinedButton.icon(
              onPressed: () => NeneOS.I.openUrl(app.web), icon: const Icon(Icons.open_in_new, size: 16), label: const Text('Website')),
        OutlinedButton.icon(
            onPressed: () => NeneOS.I.openUrl('https://f-droid.org/packages/${app.id}/'),
            icon: const Icon(Icons.storefront_outlined, size: 16),
            label: const Text('On f-droid.org')),
      ]),
    ]);
  }
}

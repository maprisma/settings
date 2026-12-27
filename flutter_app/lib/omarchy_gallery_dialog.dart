import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'omarchy_theme_catalog.dart';
import 'windows_hardware.dart' show Labels;
import 'windows_theme_library.dart';

class OmarchyGalleryDialog extends StatefulWidget {
  const OmarchyGalleryDialog({
    super.key,
    required this.library,
    required this.t,
    required this.openUrl,
    required this.onInstalled,
  });

  final WindowsThemeLibrary library;
  final Labels t;
  final Future<void> Function(Uri) openUrl;
  final Future<void> Function([String? changedThemeId]) onInstalled;

  @override
  State<OmarchyGalleryDialog> createState() => _OmarchyGalleryDialogState();
}

class _OmarchyGalleryDialogState extends State<OmarchyGalleryDialog> {
  OmarchyCatalogResult? _catalog;
  Object? _error;
  bool _loading = true;
  String _query = '';
  String _mode = '';
  String _sort = 'stars';
  String? _busySlug;
  double _progress = 0;
  late Map<String, String> _installed = widget.library.installedOmarchyCommits();
  final _searchCtrl = TextEditingController();
  late final _ThumbLoadQueue _thumbQueue = _ThumbLoadQueue(
    widget.library.catalog,
  );
  int _thumbRefreshGen = 0;

  Labels get t => widget.t;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _thumbQueue.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({bool force = false}) async {
    setState(() {
      _loading = true;
      _error = null;
      if (force) {
        _thumbRefreshGen++;
        _thumbQueue.reset();
      }
    });
    try {
      final res = await widget.library.catalog.load(force: force);
      if (!mounted) return;
      setState(() {
        _catalog = res;
        _installed = widget.library.installedOmarchyCommits();
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  List<OmarchyCatalogEntry> get _filtered {
    final all = _catalog?.entries ?? const <OmarchyCatalogEntry>[];
    final q = _query.trim().toLowerCase();
    final list = [
      for (final e in all)
        if ((_mode.isEmpty || e.mode == _mode) &&
            (q.isEmpty ||
                e.name.toLowerCase().contains(q) ||
                e.slug.toLowerCase().contains(q) ||
                e.author.toLowerCase().contains(q) ||
                e.description.toLowerCase().contains(q) ||
                e.tags.any((tag) => tag.toLowerCase().contains(q))))
          e,
    ];
    if (_sort == 'name') {
      list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    } else {
      list.sort((a, b) {
        final cmp = b.stars.compareTo(a.stars);
        return cmp != 0
            ? cmp
            : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    }
    return list;
  }

  Future<void> _install(
    OmarchyCatalogEntry entry, {
    bool applyAfter = false,
  }) async {
    if (_busySlug != null) return;
    final onInstalled = widget.onInstalled;
    setState(() {
      _busySlug = entry.slug;
      _progress = 0;
    });
    try {
      await widget.library.catalog.install(
        entry,
        onProgress: (v) {
          if (mounted && (v == 1 || v - _progress >= 0.03)) {
            setState(() => _progress = v);
          }
        },
      );
      await onInstalled('omarchy:${entry.slug}');
      if (!mounted) return;
      _installed = widget.library.installedOmarchyCommits();
      if (applyAfter) {
        Navigator.of(context).pop('omarchy:${entry.slug}');
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t(
                '${entry.name} downloaded to your theme library.',
                '${entry.name} in die Theme-Bibliothek heruntergeladen.',
              ),
            ),
          ),
        );
      }
    } on Object catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t(
              'Could not download ${entry.name}: $e',
              '${entry.name} konnte nicht heruntergeladen werden: $e',
            ),
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _busySlug = null;
          _progress = 0;
        });
      }
    }
  }

  Future<void> _remove(OmarchyCatalogEntry entry) async {
    if (_busySlug != null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t('Remove theme?', 'Design entfernen?')),
        content: Text(
          t(
            'Remove installed theme "${entry.name}"?',
            'Installiertes Design „${entry.name}“ entfernen?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(t('Cancel', 'Abbrechen')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(t('Remove', 'Entfernen')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _busySlug != null) return;
    setState(() => _busySlug = entry.slug);
    try {
      await widget.library.removeTheme('omarchy:${entry.slug}');
      await widget.onInstalled('omarchy:${entry.slug}');
      _installed = widget.library.installedOmarchyCommits();
    } on FileSystemException catch (e) {
      widget.library.invalidateCache();
      await widget.onInstalled();
      _installed = widget.library.installedOmarchyCommits();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.t(
                'Could not remove ${entry.name}: ${e.message}',
                '${entry.name} konnte nicht entfernt werden: ${e.message}',
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busySlug = null);
    }
  }

  Color? _hex(String? v) {
    if (v == null || v.length != 7 || !v.startsWith('#')) return null;
    final n = int.tryParse(v.substring(1), radix: 16);
    return n == null ? null : Color(0xff000000 | n);
  }

  Widget _tile(OmarchyCatalogEntry entry) {
    final scheme = Theme.of(context).colorScheme;
    final installedCommit = _installed[entry.slug.toLowerCase()];
    final isInstalled = installedCommit != null;
    final hasUpdate = isInstalled && installedCommit != entry.commit;
    final isBusy = _busySlug == entry.slug;
    final swatches = [
      for (final k in const ['background', 'accent', 'red', 'green', 'yellow', 'blue'])
        ?_hex(entry.colors[k]),
    ];

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _OmarchyThumbImage(
                  key: ValueKey('thumb:${entry.slug}@${entry.commit}'),
                  entry: entry,
                  queue: _thumbQueue,
                  refreshGeneration: _thumbRefreshGen,
                  fallback: _paletteFallback(entry, swatches),
                ),
                if (isInstalled)
                  Positioned(
                    left: 8,
                    top: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: hasUpdate ? scheme.tertiary : scheme.primary,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        hasUpdate
                            ? t('Update', 'Update')
                            : t('Installed', 'Installiert'),
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: hasUpdate
                              ? scheme.onTertiary
                              : scheme.onPrimary,
                        ),
                      ),
                    ),
                  ),
                if (isBusy)
                  ColoredBox(
                    color: Colors.black45,
                    child: Center(
                      child: CircularProgressIndicator(
                        value: _progress > 0 && _progress < 1 ? _progress : null,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        entry.name,
                        key: ValueKey('omarchy-title-${entry.slug}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    Icon(
                      entry.mode == 'light'
                          ? Icons.light_mode_outlined
                          : Icons.dark_mode_outlined,
                      size: 15,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '★ ${entry.stars}',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (entry.author.isNotEmpty) entry.author,
                    if (entry.backgroundCount > 0)
                      t(
                        '${entry.backgroundCount} wallpapers',
                        '${entry.backgroundCount} Hintergründe',
                      ),
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (final c in swatches)
                      Container(
                        width: 14,
                        height: 14,
                        margin: const EdgeInsets.only(right: 4),
                        decoration: BoxDecoration(
                          color: c,
                          borderRadius: BorderRadius.circular(3),
                          border: Border.all(color: scheme.outlineVariant),
                        ),
                      ),
                    const Spacer(),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: t('Open GitHub repository', 'GitHub-Repository öffnen'),
                      icon: const Icon(Icons.open_in_new, size: 16),
                      onPressed: () {
                        final uri = Uri.tryParse(entry.repo);
                        if (uri != null) widget.openUrl(uri);
                      },
                    ),
                  ],
                ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (!isInstalled || hasUpdate)
                        FilledButton.tonal(
                          key: ValueKey('omarchy-install-${entry.slug}'),
                          onPressed: _busySlug != null
                              ? null
                              : () => _install(entry, applyAfter: false),
                          child: Text(
                            hasUpdate
                                ? t('Update', 'Aktualisieren')
                                : t('Download', 'Herunterladen'),
                          ),
                        ),
                      if (!isInstalled)
                        FilledButton(
                          key: ValueKey('omarchy-apply-${entry.slug}'),
                          onPressed: _busySlug != null
                              ? null
                              : () => _install(entry, applyAfter: true),
                          child: Text(t('Download & apply', 'Laden & anwenden')),
                        )
                      else ...[
                        FilledButton(
                          key: ValueKey('omarchy-use-${entry.slug}'),
                          onPressed: _busySlug != null
                              ? null
                              : () => Navigator.of(context).pop(
                                  'omarchy:${entry.slug}',
                                ),
                          child: Text(t('Apply', 'Anwenden')),
                        ),
                        OutlinedButton(
                          key: ValueKey('omarchy-remove-${entry.slug}'),
                          onPressed: _busySlug != null
                              ? null
                              : () => _remove(entry),
                          child: Text(t('Remove', 'Entfernen')),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
          ),
        ],
      ),
    );
  }

  Widget _paletteFallback(OmarchyCatalogEntry entry, List<Color> swatches) {
    final bg = _hex(entry.colors['background']) ?? Colors.black87;
    final fg = _hex(entry.colors['foreground']) ?? Colors.white;
    return ColoredBox(
      color: bg,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: fg, fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            Row(
              children: [
                for (final c in swatches)
                  Expanded(
                    child: Container(
                      height: 10,
                      margin: const EdgeInsets.only(right: 3),
                      color: c,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    return PopScope(
      canPop: _busySlug == null,
      child: Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960, maxHeight: 720),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t('Discover Omarchy themes', 'Omarchy-Themes entdecken'),
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        Text(
                          _catalog == null
                              ? omarchyMarketplaceUrl
                              : t(
                                  '${_catalog!.entries.length} themes from themes.omarchy.org${_catalog!.stale ? " (cached offline)" : ""}',
                                  '${_catalog!.entries.length} Themes von themes.omarchy.org${_catalog!.stale ? " (Offline-Cache)" : ""}',
                                ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: t('Refresh catalog', 'Katalog aktualisieren'),
                    onPressed: _loading ? null : () => _load(force: true),
                    icon: const Icon(Icons.refresh),
                  ),
                  IconButton(
                    tooltip: t('Close', 'Schließen'),
                    onPressed: _busySlug != null
                        ? null
                        : () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 240,
                    child: TextField(
                      key: const ValueKey('omarchy-catalog-search'),
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _query = v),
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search, size: 18),
                        hintText: t('Search Omarchy themes…', 'Omarchy-Themes suchen…'),
                        suffixIcon: _query.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close, size: 16),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _query = '');
                                },
                              ),
                      ),
                    ),
                  ),
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(value: '', label: Text(t('All', 'Alle'))),
                      ButtonSegment(value: 'dark', label: Text(t('Dark', 'Dunkel'))),
                      ButtonSegment(value: 'light', label: Text(t('Light', 'Hell'))),
                    ],
                    selected: {_mode},
                    onSelectionChanged: (s) => setState(() => _mode = s.first),
                  ),
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: 'stars',
                        label: Text(t('Popular', 'Beliebt')),
                      ),
                      ButtonSegment(
                        value: 'name',
                        label: Text(t('Name', 'Name')),
                      ),
                    ],
                    selected: {_sort},
                    onSelectionChanged: (s) => setState(() => _sort = s.first),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_error != null && _catalog != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 18,
                        color: Theme.of(context).colorScheme.onErrorContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          t(
                            'Could not refresh Omarchy theme catalog.',
                            'Omarchy-Theme-Katalog konnte nicht aktualisiert werden.',
                          ),
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context).colorScheme.onErrorContainer,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: _loading ? null : () => _load(force: true),
                        child: Text(t('Retry', 'Erneut')),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Expanded(
                child: _loading && _catalog == null
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null && _catalog == null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              t(
                                'Could not load Omarchy theme catalog.',
                                'Omarchy-Theme-Katalog konnte nicht geladen werden.',
                              ),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton(
                              onPressed: () => _load(force: true),
                              child: Text(t('Try again', 'Erneut versuchen')),
                            ),
                          ],
                        ),
                      )
                    : list.isEmpty
                    ? Center(
                        child: Text(
                          t('No matching themes.', 'Keine passenden Themes.'),
                        ),
                      )
                    : LayoutBuilder(
                        builder: (context, box) {
                          final cols = ((box.maxWidth + 12) / 280).floor().clamp(1, 3);
                          final rows = (list.length + cols - 1) ~/ cols;
                          return ListView.separated(
                            itemCount: rows,
                            separatorBuilder: (_, _) => const SizedBox(height: 12),
                            itemBuilder: (_, row) {
                              final start = row * cols;
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (var c = 0; c < cols; c++) ...[
                                    if (c > 0) const SizedBox(width: 12),
                                    Expanded(
                                      child: start + c < list.length
                                          ? _tile(list[start + c])
                                          : const SizedBox.shrink(),
                                    ),
                                  ],
                                ],
                              );
                            },
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }
}

class _ThumbHandle {
  const _ThumbHandle({
    required this.key,
    required this.future,
    required this.tracked,
  });

  final String key;
  final Future<File?> future;
  final bool tracked;
}

class _ThumbRequest {
  _ThumbRequest(this.entry);

  final OmarchyCatalogEntry entry;
  final Completer<File?> completer = Completer<File?>();
  int refCount = 0;
  bool started = false;
}

class _ThumbLoadQueue {
  _ThumbLoadQueue(this.catalog);

  static const int _maxConcurrent = 4;

  final OmarchyThemeCatalog catalog;
  final _pending = <String, _ThumbRequest>{};
  final _queue = <String>{};
  final _failed = <String>{};
  int _inFlight = 0;
  int _generation = 0;
  bool _disposed = false;

  _ThumbHandle acquire(OmarchyCatalogEntry entry) {
    final key = '${entry.slug}:${entry.commit}';
    final diskCached = catalog.cachedPreview(entry.slug, entry.commit);
    if (diskCached != null) {
      _failed.remove(key);
      return _ThumbHandle(
        key: key,
        future: Future.value(diskCached),
        tracked: false,
      );
    }
    if (_disposed || _failed.contains(key)) {
      return _ThumbHandle(key: key, future: Future.value(null), tracked: false);
    }
    var req = _pending[key];
    if (req == null) {
      req = _ThumbRequest(entry);
      _pending[key] = req;
      _queue.add(key);
    }
    req.refCount++;
    _pump();
    return _ThumbHandle(key: key, future: req.completer.future, tracked: true);
  }

  void release(_ThumbHandle handle) {
    if (!handle.tracked) return;
    final req = _pending[handle.key];
    if (req == null) return;
    req.refCount--;
    if (req.refCount <= 0 && !req.started) {
      _queue.remove(handle.key);
      _pending.remove(handle.key);
      if (!req.completer.isCompleted) {
        req.completer.complete(null);
      }
    }
  }

  void reset() {
    _generation++;
    _failed.clear();
    for (final key in _queue.toList()) {
      final req = _pending.remove(key);
      if (req != null && !req.started && !req.completer.isCompleted) {
        req.completer.complete(null);
      }
    }
    _queue.clear();
  }

  void markCorrupt(OmarchyCatalogEntry entry) {
    final key = '${entry.slug}:${entry.commit}';
    _failed.add(key);
    catalog.invalidatePreview(entry.slug, entry.commit);
  }

  void dispose() {
    _disposed = true;
    reset();
  }

  void _pump() {
    while (!_disposed && _inFlight < _maxConcurrent && _queue.isNotEmpty) {
      final key = _queue.first;
      _queue.remove(key);
      final req = _pending[key];
      if (req == null || req.refCount <= 0 || req.started) continue;
      req.started = true;
      _inFlight++;
      final gen = _generation;
      catalog.ensurePreview(req.entry).then(
        (file) {
          _finish(key, req, gen, file);
        },
        onError: (_) {
          _finish(key, req, gen, null);
        },
      );
    }
  }

  void _finish(String key, _ThumbRequest req, int gen, File? file) {
    _inFlight--;
    if (identical(_pending[key], req)) {
      _pending.remove(key);
    }
    if (!_disposed && gen == _generation) {
      if (file == null) {
        _failed.add(key);
      } else {
        _failed.remove(key);
      }
    }
    if (!req.completer.isCompleted) {
      req.completer.complete(file);
    }
    if (!_disposed) {
      _pump();
    }
  }
}

class _OmarchyThumbImage extends StatefulWidget {
  const _OmarchyThumbImage({
    super.key,
    required this.entry,
    required this.queue,
    required this.refreshGeneration,
    required this.fallback,
  });

  final OmarchyCatalogEntry entry;
  final _ThumbLoadQueue queue;
  final int refreshGeneration;
  final Widget fallback;

  @override
  State<_OmarchyThumbImage> createState() => _OmarchyThumbImageState();
}

class _OmarchyThumbImageState extends State<_OmarchyThumbImage> {
  late _ThumbHandle _handle = _acquire();
  bool _failedResult = false;
  bool _decodeFailed = false;

  _ThumbHandle _acquire() {
    _failedResult = false;
    _decodeFailed = false;
    final handle = widget.queue.acquire(widget.entry);
    handle.future.then((file) {
      if (mounted && identical(_handle, handle)) {
        _failedResult = file == null;
      }
    });
    return handle;
  }

  @override
  void didUpdateWidget(covariant _OmarchyThumbImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final entryChanged = oldWidget.entry.slug != widget.entry.slug ||
        oldWidget.entry.commit != widget.entry.commit ||
        oldWidget.queue != widget.queue;
    final retryFailed = oldWidget.refreshGeneration != widget.refreshGeneration &&
        _failedResult;
    if (entryChanged || retryFailed) {
      oldWidget.queue.release(_handle);
      _handle = _acquire();
    }
  }

  @override
  void dispose() {
    widget.queue.release(_handle);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_decodeFailed) return widget.fallback;
    return FutureBuilder<File?>(
      future: _handle.future,
      builder: (context, snap) {
        final file = snap.data;
        if (file != null && file.existsSync()) {
          return Image.file(
            file,
            fit: BoxFit.cover,
            cacheWidth: 480,
            errorBuilder: (_, _, _) {
              _failedResult = true;
              widget.queue.markCorrupt(widget.entry);
              if (!_decodeFailed) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && !_decodeFailed) {
                    setState(() => _decodeFailed = true);
                  }
                });
              }
              return widget.fallback;
            },
          );
        }
        return widget.fallback;
      },
    );
  }
}

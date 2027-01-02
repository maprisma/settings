import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr, trf;

import 'core_call.dart';
import 'omarchy_theme_catalog.dart';

typedef _Item = ({
  String name,
  String detail,
  String search,
  String mode,
  String action,
  Future<File?> Function() preview,
  Future<void> Function() download,
});

Directory linuxThemesRoot() {
  final xdg = Platform.environment['XDG_CONFIG_HOME'];
  final config = xdg != null && xdg.startsWith('/')
      ? xdg
      : '${Platform.environment['HOME']}/.config';
  return Directory('$config/maprisma-theme/themes');
}

/// A single lazy gallery for local filtering of the complete Omarchy catalog
/// and explicit, paginated searches on Wallhaven.
class LinuxGallery extends StatefulWidget {
  const LinuxGallery({
    super.key,
    required this.core,
    this.wallpaperSlug,
    this.catalog,
  });
  final CoreCall core;
  final String? wallpaperSlug;
  final OmarchyThemeCatalog? catalog;
  @override
  State<LinuxGallery> createState() => _LinuxGalleryState();
}

class _LinuxGalleryState extends State<LinuxGallery> {
  late final catalog = widget.catalog ?? OmarchyThemeCatalog(linuxThemesRoot());
  bool get themes => widget.wallpaperSlug == null;
  final search = TextEditingController();
  String query = '', mode = '';
  String? error;
  int page = 1, last = 1;
  bool busy = false, stale = false;
  List<_Item> items = [];
  final downloaded = <_Item>{};
  final previews = <_Item, Future<File?>>{};
  final scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    if (themes) load();
  }

  @override
  void dispose() {
    search.dispose();
    scroll.dispose();
    super.dispose();
  }

  _Item themeItem(OmarchyCatalogEntry e, Map<String, String> installed) {
    final version = installed[e.slug];
    return (
      name: e.name,
      detail: [
        e.author,
        e.mode,
        '★ ${e.stars}',
      ].where((s) => s.isNotEmpty).join(' · '),
      search: [
        e.name,
        e.slug,
        e.author,
        e.description,
        ...e.tags,
      ].join(' ').toLowerCase(),
      mode: e.mode,
      action: version == null
          ? tr('Download')
          : version == e.commit
          ? ''
          : tr('Update'),
      preview: () => catalog.ensurePreview(e),
      download: () async {
        await catalog.install(e);
      },
    );
  }

  _Item wallItem(Map w) => (
    name: '${w['resolution']}',
    detail: '${w['file_name']}',
    search: '',
    mode: '',
    action: w['added'] == true ? '' : tr('Download'),
    preview: () async {
      final path = (await widget.core('theme.wallhaven.thumb', {
        'item': w,
      }))['path'];
      return path is String ? File(path) : null;
    },
    download: () async {
      await widget.core('theme.wallhaven.add', {
        'slug': widget.wallpaperSlug,
        'item': w,
      });
    },
  );

  Future<void> load({int number = 1, bool force = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      items = [];
      previews.clear();
      downloaded.clear();
    });
    try {
      if (themes) {
        final result = await catalog.load(force: force);
        final installed = <String, String>{};
        if (await catalog.themesRoot.exists()) {
          await for (final dir in catalog.themesRoot.list(followLinks: false)) {
            if (dir is! Directory ||
                !dir.uri.pathSegments.any((v) => v.startsWith('omarchy-'))) {
              continue;
            }
            final file = File('${dir.path}/.omarchy-theme.json');
            try {
              if (await file.length() > 65536) continue;
              final meta = jsonDecode(await file.readAsString());
              if (meta is Map &&
                  meta['slug'] is String &&
                  meta['commit'] is String &&
                  dir.path.endsWith('/omarchy-${meta['slug']}')) {
                installed[meta['slug'] as String] = meta['commit'] as String;
              }
            } on FileSystemException {
              continue;
            } on FormatException {
              continue;
            }
          }
        }
        stale = result.stale;
        items = [
          for (final entry in result.entries) themeItem(entry, installed),
        ];
      } else {
        final res = await widget.core('theme.wallhaven.search', {
          'slug': widget.wallpaperSlug,
          'query': query,
          'page': number,
        });
        page = number;
        last = res['last_page'] as int? ?? number;
        items = [for (final w in res['results'] as List) wallItem(w as Map)];
      }
      if (mounted && scroll.hasClients) scroll.jumpTo(0);
    } on Object catch (e) {
      error = '$e';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> download(_Item item) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await item.download();
      downloaded.add(item);
    } on Object catch (e) {
      error = '$e';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final filter = query.toLowerCase();
    final list = themes
        ? [
            for (final i in items)
              if ((mode.isEmpty || i.mode == mode) && i.search.contains(filter))
                i,
          ]
        : items;
    void submit() {
      if (!busy) {
        query = search.text.trim();
        load();
      }
    }

    return PopScope(
      canPop: !busy || items.isEmpty,
      child: Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1050, maxHeight: 800),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        themes ? tr('Discover Omarchy themes') : 'Wallhaven',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    ),
                    if (themes)
                      IconButton(
                        tooltip: tr('Refresh catalog'),
                        onPressed: busy ? null : () => load(force: true),
                        icon: const Icon(Icons.refresh),
                      ),
                    IconButton(
                      tooltip: tr('Close'),
                      onPressed: busy && items.isNotEmpty
                          ? null
                          : () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                TextField(
                  autofocus: true,
                  controller: search,
                  onChanged: themes
                      ? (v) => setState(() {
                          query = v.trim();
                          if (scroll.hasClients) scroll.jumpTo(0);
                        })
                      : null,
                  onSubmitted: themes ? null : (_) => submit(),
                  decoration: InputDecoration(
                    hintText: themes
                        ? tr('Search Omarchy themes…')
                        : tr('Search Wallhaven…'),
                    prefixIcon: themes ? const Icon(Icons.search) : null,
                    suffixIcon: themes
                        ? null
                        : IconButton(
                            tooltip: tr('Search'),
                            onPressed: busy ? null : submit,
                            icon: const Icon(Icons.search),
                          ),
                  ),
                ),
                if (themes)
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final v in ['', 'dark', 'light'])
                        ChoiceChip(
                          label: Text(
                            v == ''
                                ? tr('All')
                                : v == 'dark'
                                ? tr('Dark')
                                : tr('Light'),
                          ),
                          selected: mode == v,
                          onSelected: (_) => setState(() => mode = v),
                        ),
                      Text('${list.length} / ${items.length}'),
                      if (stale) Text(tr('Showing cached results')),
                    ],
                  ),
                if (busy) const LinearProgressIndicator(),
                if (error != null)
                  Text(
                    error!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                Expanded(
                  child: list.isEmpty
                      ? Center(
                          child: Text(
                            busy
                                ? ''
                                : themes
                                ? tr('No matching themes.')
                                : tr('Enter a search and press Return'),
                          ),
                        )
                      : GridView.builder(
                          controller: scroll,
                          gridDelegate:
                              const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 290,
                                mainAxisExtent: 212,
                                crossAxisSpacing: 8,
                                mainAxisSpacing: 8,
                              ),
                          itemCount: list.length,
                          itemBuilder: (context, index) {
                            final i = list[index];
                            final done =
                                downloaded.contains(i) || i.action.isEmpty;
                            return Card(
                              clipBehavior: Clip.antiAlias,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(
                                    child: FutureBuilder<File?>(
                                      future: previews.putIfAbsent(
                                        i,
                                        i.preview,
                                      ),
                                      builder: (context, snap) {
                                        final file = snap.data;
                                        return file == null
                                            ? const Icon(Icons.image_outlined)
                                            : Image.file(
                                                file,
                                                cacheWidth: 520,
                                                fit: BoxFit.cover,
                                                errorBuilder: (_, _, _) =>
                                                    const Icon(
                                                      Icons
                                                          .broken_image_outlined,
                                                    ),
                                              );
                                      },
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          i.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context)
                                              .textTheme
                                              .titleSmall,
                                        ),
                                        Text(
                                          i.detail,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall,
                                        ),
                                        TextButton.icon(
                                          onPressed: busy || done
                                              ? null
                                              : () => download(i),
                                          icon: Icon(
                                            done ? Icons.check : Icons.download,
                                            size: 16,
                                          ),
                                          label: Text(
                                            done ? tr('Installed') : i.action,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
                if (!themes && last > 1)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: tr('Previous'),
                        onPressed: busy || page <= 1
                            ? null
                            : () => load(number: page - 1),
                        icon: const Icon(Icons.chevron_left),
                      ),
                      Text(trf('{0} / {1}', [page, last])),
                      IconButton(
                        tooltip: tr('Next'),
                        onPressed: busy || page >= last
                            ? null
                            : () => load(number: page + 1),
                        icon: const Icon(Icons.chevron_right),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

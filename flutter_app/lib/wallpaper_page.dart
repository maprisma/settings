import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:maprisma_manager_core/maprisma_manager_core.dart' show tr, trf;
import 'package:maprisma_ui/settings.dart';

import 'core_call.dart';
import 'desktop_page.dart';
import 'linux_gallery.dart';

class WallpaperPage extends StatefulWidget {
  const WallpaperPage({
    super.key,
    required this.core,
    required this.onThemes,
    this.initialSlug,
    this.searchFocus,
  });
  final CoreCall core;
  final VoidCallback onThemes;
  final String? initialSlug;
  final FocusNode? searchFocus;
  @override
  State<WallpaperPage> createState() => _WallpaperPageState();
}

class _WallpaperPageState extends State<WallpaperPage>
    with PageRefreshListener {
  List<Map> themes = [], walls = [];
  String? slug, error;
  String query = '';
  bool busy = false, hidden = false, current = false;
  @override
  void initState() {
    super.initState();
    slug = widget.initialSlug;
    load();
  }

  @override
  void onPageRefresh() {
    if (!busy) load();
  }

  Future<void> load() async {
    if (!mounted) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final res = await widget.core('theme.list');
      themes = (res['themes'] as List).cast<Map>();
      if (!themes.any((t) => t['slug'] == slug)) {
        slug =
            (themes.where((t) => t['current'] == true).firstOrNull ??
                    themes.firstOrNull)?['slug']
                as String?;
      }
      walls = [];
      if (slug != null) {
        final r = await widget.core('theme.wallpapers.list', {'slug': slug});
        walls = (r['wallpapers'] as List).cast<Map>();
        current = r['current'] == true;
      }
    } on Object catch (e) {
      error = '$e';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void message(String text, {SnackBarAction? action}) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text), action: action));
    }
  }

  Future<void> change(String method, Map<String, dynamic> args) async {
    if (busy || !mounted) return;
    setState(() => busy = true);
    try {
      final res = await widget.core('theme.$method', {'slug': slug, ...args});
      final receipt = res['receipt'];
      if (receipt != null) {
        message(
          tr('Wallpaper removed'),
          action: SnackBarAction(
            label: tr('Undo'),
            onPressed: () =>
                change('wallpapers.undo_delete', {'receipt': receipt}),
          ),
        );
      }
      if (res['errors'] case List errors when errors.isNotEmpty) {
        message(errors.join('\n'));
      }
      if (res['remembered'] == true && res['set'] != true) {
        message(tr('Saved for the next time you apply this theme'));
      }
      await load();
    } on Object catch (e) {
      message('$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> slideshow() async {
    try {
      final data = await widget.core('theme.slideshow');
      if (!mounted) return;
      final value = await showDialog<int>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text(tr('Wallpaper slideshow')),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              child: Text(tr('Requires the Maprisma Theme applet')),
            ),
            for (final n in [0, 5, 10, 15, 30, 60, 120])
              ListTile(
                title: Text(n == 0 ? tr('Off') : trf('{0} minutes', [n])),
                selected: n == data['minutes'],
                trailing: n == data['minutes'] ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(ctx, n),
              ),
          ],
        ),
      );
      if (value != null && mounted)
        await widget.core('theme.slideshow', {'minutes': value});
    } on Object catch (e) {
      message('$e');
    }
  }

  Future<void> pick() async {
    try {
      final files = await openFiles(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: 'Images',
            extensions: ['png', 'jpg', 'jpeg', 'webp'],
          ),
        ],
      );
      if (files.isNotEmpty) {
        await change('wallpapers.add_files', {
          'paths': [for (final f in files) f.path],
        });
      }
    } on Object catch (e) {
      message('$e');
    }
  }

  Future<void> assign(String name) async {
    try {
      final res = await widget.core('theme.auto.workspace_wallpapers', {
        'slug': slug,
      });
      if (!mounted) return;
      final map = res['map'] as Map;
      final selected = {
        for (final k in map.keys)
          if (map[k] == name) int.parse('$k'),
      };
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            title: Text(tr('Workspaces')),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    tr(
                      'The Maprisma Theme applet switches wallpapers when you change workspaces.',
                    ),
                  ),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (var n = 1; n <= 10; n++)
                        Tooltip(
                          message: '${map['$n'] ?? n}',
                          child: FilterChip(
                            label: Text('$n'),
                            selected: selected.contains(n),
                            onSelected: (on) => update(() {
                              if (on) {
                                selected.add(n);
                              } else {
                                selected.remove(n);
                              }
                            }),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('Save')),
              ),
            ],
          ),
        ),
      );
      if (ok == true) {
        await change('auto.set_workspace_wallpaper', {
          'name': name,
          'workspaces': selected.toList(),
        });
      }
    } on Object catch (e) {
      message('$e');
    }
  }

  Future<void> createTheme(String path) async {
    setState(() => busy = true);
    try {
      final palette = await widget.core('theme.custom.from_wallpaper', {
        'path': path,
      });
      if (!mounted) return;
      var name = palette['name'] as String;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Create theme from wallpaper')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                spacing: 4,
                children: [
                  for (final hex
                      in (palette['colors'] as Map).values
                          .whereType<String>()
                          .take(8))
                    if (RegExp(r'^#[a-fA-F0-9]{6}$').hasMatch(hex))
                      CircleAvatar(
                        radius: 12,
                        backgroundColor: Color(
                          0xff000000 | int.parse(hex.substring(1), radix: 16),
                        ),
                      ),
                ],
              ),
              TextFormField(
                autofocus: true,
                initialValue: name,
                onChanged: (v) => name = v.trim(),
                decoration: InputDecoration(labelText: tr('Name')),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Save')),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      final r = await widget.core('theme.custom.save', {
        'name': name,
        'colors': palette['colors'],
        'wallpaper': path,
      });
      slug = r['slug'] as String;
      message(trf('Saved {0}', [name]));
      await load();
    } on Object catch (e) {
      message('$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> preview(String path) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            InteractiveViewer(
              child: Image.file(
                File(path),
                cacheWidth: 1800,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => const Icon(Icons.broken_image),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton.filledTonal(
                tooltip: tr('Close'),
                onPressed: () => Navigator.pop(ctx),
                icon: const Icon(Icons.close),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget tile(Map w) {
    final name = w['name'] as String, path = w['path'] as String;
    final concealed = w['hidden'] == true;
    final usable = !concealed && w['problem'] == null;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Expanded(
            child: Tooltip(
              message: tr('Preview'),
              child: InkWell(
                onTap: () => preview(path),
                child: SizedBox.expand(
                  child: Image.file(
                    File(path),
                    fit: BoxFit.cover,
                    cacheWidth: 520,
                    errorBuilder: (_, _, _) =>
                        const Icon(Icons.broken_image_outlined),
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 10),
            child: Row(
              children: [
                if (w['shown'] == true)
                  Icon(
                    Icons.check_circle,
                    size: 16,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                Expanded(
                  child: Tooltip(
                    message: '${w['problem'] ?? name}',
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (usable)
                  IconButton(
                    tooltip: current
                        ? tr('Set wallpaper')
                        : tr('Use when applying this theme'),
                    onPressed: busy
                        ? null
                        : () => change('set_wallpaper', {'path': path}),
                    icon: const Icon(Icons.wallpaper),
                  ),
                PopupMenuButton<String>(
                  enabled: !busy,
                  tooltip: tr('Wallpaper actions'),
                  itemBuilder: (_) => [
                    if (usable)
                      PopupMenuItem(
                        value: 'create',
                        child: Text(tr('Create theme from wallpaper')),
                      ),
                    if (usable && !current)
                      PopupMenuItem(
                        value: 'apply',
                        child: Text(tr('Apply theme and wallpaper')),
                      ),
                    if (usable)
                      PopupMenuItem(
                        value: 'assign',
                        child: Text(tr('Workspaces')),
                      ),
                    PopupMenuItem(
                      value: 'hide',
                      child: Text(concealed ? tr('Show') : tr('Hide')),
                    ),
                    if (w['deletable'] == true)
                      PopupMenuItem(value: 'delete', child: Text(tr('Delete'))),
                  ],
                  onSelected: (v) async {
                    if (v == 'create') return createTheme(path);
                    if (v == 'apply')
                      return change('apply', {'wallpaper': path});
                    if (v == 'assign') return assign(name);
                    if (v == 'delete') {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: Text(trf('Delete “{0}”?', [name])),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(ctx),
                              child: Text(tr('Cancel')),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              child: Text(tr('Delete')),
                            ),
                          ],
                        ),
                      );
                      if (ok != true) return;
                    }
                    await change('wallpapers.$v', {
                      'name': name,
                      if (v == 'hide') 'hidden': !concealed,
                    });
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = [
      for (final w in walls)
        if ((hidden || w['hidden'] != true) &&
            w['name'].toString().toLowerCase().contains(query))
          w,
    ];
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: SettingsMetrics.sidePadding(context),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsTitle(
            tr('Wallpaper'),
            trailing: [
              IconButton(
                tooltip: tr('Wallpaper slideshow'),
                onPressed: busy ? null : slideshow,
                icon: const Icon(Icons.slideshow),
              ),
              IconButton(
                tooltip: tr('Reload'),
                onPressed: busy ? null : load,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Text(
              error!,
              maxLines: 3,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (slug == null && !busy)
            Center(
              child: FilledButton.icon(
                onPressed: widget.onThemes,
                icon: const Icon(Icons.style),
                label: Text(tr('Choose a theme')),
              ),
            ),
          if (slug != null) ...[
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                SizedBox(
                  width: 210,
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: slug,
                    items: [
                      for (final t in themes)
                        DropdownMenuItem(
                          value: t['slug'] as String,
                          child: Text(
                            '${t['name']}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: busy
                        ? null
                        : (s) {
                            slug = s;
                            walls = [];
                            load();
                          },
                  ),
                ),
                IconButton(
                  tooltip: tr('Add files'),
                  onPressed: busy ? null : pick,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                ),
                IconButton(
                  tooltip: tr('Paste from clipboard'),
                  onPressed: busy
                      ? null
                      : () => change('wallpapers.add_clipboard', {}),
                  icon: const Icon(Icons.content_paste),
                ),
                IconButton(
                  tooltip: tr('Show hidden wallpapers'),
                  isSelected: hidden,
                  onPressed: () => setState(() => hidden = !hidden),
                  icon: const Icon(Icons.visibility_off_outlined),
                  selectedIcon: const Icon(Icons.visibility),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.travel_explore),
                  label: const Text('Wallhaven'),
                  onPressed: busy
                      ? null
                      : () async {
                          await showDialog<void>(
                            context: context,
                            builder: (_) => LinuxGallery(
                              core: widget.core,
                              wallpaperSlug: slug,
                            ),
                          );
                          await load();
                        },
                ),
              ],
            ),
            TextField(
              focusNode: widget.searchFocus,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: tr('Search wallpapers'),
                suffixText: '${list.length} / ${walls.length}',
              ),
              onChanged: (v) => setState(() => query = v.trim().toLowerCase()),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: list.isEmpty
                  ? Center(
                      child: Text(busy ? '' : tr('No matching wallpapers')),
                    )
                  : GridView.builder(
                      key: PageStorageKey(slug),
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 300,
                            mainAxisExtent: 190,
                            crossAxisSpacing: 8,
                            mainAxisSpacing: 8,
                          ),
                      itemCount: list.length,
                      itemBuilder: (_, i) => tile(list[i]),
                    ),
            ),
          ],
        ],
      ),
    );
  }
}

part of 'windows_features.dart';

class DesktopTools extends StatefulWidget {
  const DesktopTools({
    super.key,
    required this.section,
    this.readPower = powerInfo,
    required this.t,
    required this.open,
  });
  final Future<Map> Function([String?]) readPower;
  final int section;
  final Labels t;
  final Future<void> Function(Uri) open;
  @override
  State<DesktopTools> createState() => _DesktopToolsState();
}

class _DesktopToolsState extends State<DesktopTools> {
  Map data = {};
  bool busy = true, failed = false, preview = false;
  Labels get t => widget.t;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([String? plan]) async {
    try {
      data = widget.section == 5
          ? await widget.readPower(plan)
          : await desktopChannel.invokeMapMethod('read') ?? {};
      failed = false;
    } on MissingPluginException {
      data = {};
    } on Exception {
      failed = true;
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> change(String name, Object value) async {
    if (busy) return;
    setState(() => busy = true);
    var ok = await applyDesktop(name, value);
    if (name == 'display' && ok) {
      bool? keep;
      if (mounted) {
        keep = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _DisplayConfirmation(t),
        );
      }
      ok = await applyDesktop(keep == true ? 'keep' : 'restore');
      if (!ok) await applyDesktop('restore');
    }
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t(
              'Could not apply this setting.',
              'Einstellung konnte nicht übernommen werden.',
            ),
          ),
        ),
      );
    }
    await load();
  }

  Widget level(String name, String title, int min, int max) {
    final value = (data[name] as int).clamp(min, max);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$title · ${name == "opacity" ? "${(value / 2.55).round()}%" : value}',
        ),
        Slider(
          value: value.toDouble(),
          min: min.toDouble(),
          max: max.toDouble(),
          divisions: max - min,
          onChanged: busy
              ? null
              : (v) => setState(() => data[name] = v.round()),
          onChangeEnd: (v) => change(name, v.round()),
        ),
      ],
    );
  }

  Widget screen(Map display) {
    final modes = display['modes'] as List;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.monitor),
      title: Text(display['name'] as String),
      subtitle: Text("${display['mode']} · ${display['hz']} Hz"),
      trailing: PopupMenuButton<int>(
        tooltip: t('Resolution', 'Auflösung'),
        enabled: !busy && modes.isNotEmpty,
        icon: const Icon(Icons.aspect_ratio),
        onSelected: (index) => change('display', [display['name'], index]),
        itemBuilder: (_) => [
          for (int i = 0; i + 1 < modes.length; i += 2)
            CheckedPopupMenuItem(
              value: modes[i] as int,
              checked: modes[i + 1] == display['mode'],
              child: Text(modes[i + 1] as String),
            ),
        ],
      ),
    );
  }

  Widget battery(Map b) {
    final full = b['full'], design = b['design'];
    final health = full is num && design is num
        ? batteryHealth(full, design)
        : null;
    if (health == null) return const SizedBox.shrink();
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.battery_charging_full),
      title: Text(
        '${t("Battery health", "Akkuzustand")} · ${health.toStringAsFixed(1)}%',
      ),
      subtitle: Text(
        '${t("Full / design capacity", "Voll / Nennkapazität")}: $full / $design mWh',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    if (data.isEmpty && !busy && !failed && widget.section != 4) {
      return const SizedBox.shrink();
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(switch (widget.section) {
                    2 => t('Displays & input', 'Bildschirme & Eingabe'),
                    4 => t('Visual effects', 'Visuelle Effekte'),
                    _ => t('Power plans & battery', 'Energiesparpläne & Akku'),
                  }, style: Theme.of(context).textTheme.titleMedium),
                ),
                IconButton(
                  tooltip: t('Refresh', 'Aktualisieren'),
                  onPressed: busy
                      ? null
                      : () {
                          setState(() => busy = true);
                          load();
                        },
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            if (busy) Text(t('Loading…', 'Laden…')),
            if (failed)
              Text(
                t(
                  'Unavailable. Check Windows Settings or retry.',
                  'Nicht verfügbar. Windows-Einstellungen prüfen oder erneut versuchen.',
                ),
              ),
            if (widget.section == 2) ...[
              for (final d in data['screens'] ?? []) screen(d),
              if (data['mouse'] is int)
                level(
                  'mouse',
                  t('Pointer speed', 'Zeigergeschwindigkeit'),
                  1,
                  20,
                ),
              if (data['keyboard'] is int)
                level(
                  'keyboard',
                  t('Keyboard repeat rate', 'Tastatur-Wiederholrate'),
                  0,
                  31,
                ),
              Wrap(
                children: [
                  for (final link in [
                    ('mousetouchpad', t('Mouse', 'Maus')),
                    ('easeofaccess-keyboard', t('Keyboard', 'Tastatur')),
                    (
                      'display-advanced',
                      t('Advanced display', 'Erweiterte Anzeige'),
                    ),
                  ])
                    TextButton(
                      onPressed: () =>
                          widget.open(Uri.parse('ms-settings:${link.$1}')),
                      child: Text(link.$2),
                    ),
                ],
              ),
            ],
            if (widget.section == 4) ...[
              if (data['animation'] is bool)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    t(
                      'Windows client animations',
                      'Windows-Fensteranimationen',
                    ),
                  ),
                  value: data['animation'] as bool,
                  onChanged: busy
                      ? null
                      : (v) => change('animation', v ? 1 : 0),
                ),
              if (data['opacity'] is int)
                level(
                  'opacity',
                  t(
                    'Settings window opacity (this session)',
                    'Deckkraft der Einstellungen (diese Sitzung)',
                  ),
                  190,
                  255,
                ),
              Container(
                height: 88,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: AnimatedAlign(
                  duration: data['animation'] == false
                      ? Duration.zero
                      : const Duration(milliseconds: 450),
                  curve: Curves.easeInOutCubic,
                  alignment: preview
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  child: AnimatedContainer(
                    duration: data['animation'] == false
                        ? Duration.zero
                        : const Duration(milliseconds: 450),
                    width: preview ? 110 : 68,
                    height: preview ? 66 : 44,
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      Icons.web_asset,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                ),
              ),
              Wrap(
                children: [
                  TextButton.icon(
                    onPressed: () => setState(() => preview = !preview),
                    icon: const Icon(Icons.play_arrow),
                    label: Text(t('Preview motion', 'Bewegung testen')),
                  ),
                  TextButton(
                    onPressed: () =>
                        widget.open(Uri.parse('ms-settings:colors')),
                    child: Text(
                      t('Windows transparency', 'Windows-Transparenz'),
                    ),
                  ),
                ],
              ),
            ],
            if (widget.section == 5) ...[
              for (final b in data['batteries'] ?? []) battery(b),
              for (final plan in data['plans'] ?? [])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    plan['IsActive'] == true
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                  ),
                  title: Text(plan['ElementName'] as String),

                  onTap: busy || plan['IsActive'] == true
                      ? null
                      : () {
                          setState(() => busy = true);
                          load(plan['InstanceID'] as String);
                        },
                ),
              if (!busy && (data['plans'] as List? ?? []).isEmpty)
                Text(
                  t(
                    'No power plans reported.',
                    'Keine Energiesparpläne gemeldet.',
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DisplayConfirmation extends StatefulWidget {
  const _DisplayConfirmation(this.t);
  final Labels t;
  @override
  State<_DisplayConfirmation> createState() => _DisplayConfirmationState();
}

class _DisplayConfirmationState extends State<_DisplayConfirmation> {
  late final Timer timer;
  int remaining = 14;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (remaining <= 1) {
        timer.cancel();
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context, false);
        }
      } else {
        setState(() => remaining--);
      }
    });
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.t('Keep resolution?', 'Auflösung beibehalten?')),
    content: Text(
      widget.t(
        'Reverting in $remaining seconds.',
        'Wird in $remaining Sekunden zurückgesetzt.',
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(widget.t('Revert', 'Zurücksetzen')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        child: Text(widget.t('Keep', 'Beibehalten')),
      ),
    ],
  );
}

import 'package:maprisma_core_kit/desktop.dart' as kit;
import 'package:maprisma_core_kit/process.dart' show ProcessRunner, RunOutput;

import 'catalog_model.dart' show DesktopId;
import 'context.dart';

/// `desktop.look`: the desktop's palette, window corners, dark-mode flag, and fonts,
/// delegated to `maprisma_core_kit/desktop.dart` using [ctx]'s paths, runner, and clock.
Future<Map<String, dynamic>> desktopLook(Ctx ctx) => kit.readDesktopLook(
  desktop: _desktop(ctx.desktop),
  paths: _paths(ctx),
  hypr: _hyprFor(ctx),
  gtk: _gtkFor(ctx),
);

/// The desktop's interface and monospace font families (`{ui, mono}`).
Future<Map<String, String>> desktopFonts(Ctx ctx) => kit.readDesktopFonts(
  desktop: _desktop(ctx.desktop),
  paths: _paths(ctx),
  gtk: _gtkFor(ctx),
);

/// Forgets the cached GTK fonts of [ctx], so `desktop.look` reads them again at once (after the
/// Appearance page changed one).
void forgetDesktopFonts(Ctx ctx) => _gtkCache[ctx] = null;

/// Hyprland's window corner rounding (`decoration:rounding`), cached per [ctx] for 30 s.
Future<int?> hyprRounding(Ctx ctx) => _hyprFor(ctx).read();

kit.DesktopId _desktop(DesktopId id) => switch (id) {
  DesktopId.cosmic => kit.DesktopId.cosmic,
  DesktopId.kde => kit.DesktopId.kde,
  DesktopId.hyprland => kit.DesktopId.hyprland,
  DesktopId.other => kit.DesktopId.other,
};

kit.LookPaths _paths(Ctx ctx) => kit.LookPaths(
  config: ctx.paths.config,
  state: ctx.paths.state,
  root: ctx.paths.root,
);

/// The kit's process hooks run `gsettings` / `hyprctl` through [ctx]'s runner (its PATH and
/// environment, so tests can put fakes first); only a clean exit 0 counts.
final class _CtxProcessRunner implements ProcessRunner {
  _CtxProcessRunner(this.ctx);
  final Ctx ctx;

  @override
  Future<RunOutput> run(
    List<String> argv, {
    Duration? timeout,
    int? maxBytes,
    String? stdin,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
  }) async {
    final r = timeout == null ? await ctx.runner.run(argv) : await ctx.runner.run(argv, timeout: timeout);
    return RunOutput(exitCode: r.code, stdout: r.stdout, stderr: r.stderr);
  }
}

final _gtkCache = Expando<kit.GtkFonts>('gtkFonts');
final _hyprCache = Expando<kit.HyprRounding>('hyprRounding');

kit.GtkFonts _gtkFor(Ctx ctx) =>
    _gtkCache[ctx] ??= kit.GtkFonts(processRunner: _CtxProcessRunner(ctx), clock: ctx.clock);

kit.HyprRounding _hyprFor(Ctx ctx) =>
    _hyprCache[ctx] ??= kit.HyprRounding(processRunner: _CtxProcessRunner(ctx), clock: ctx.clock);

/// Desktop backends for the Shortcuts page on KDE Plasma and COSMIC.
///
/// The page's state (`custom` / `overrides` / `disabled` in shortcuts.json) is the same on every
/// desktop. On Hyprland it is rendered to Lua (shortcuts.dart); on KDE and COSMIC a
/// [NativeShortcuts] backend reads the desktop's own shortcuts and writes the state into the
/// desktop's own store, so the shortcuts work without Maprisma Settings running.
///
/// Action kinds on these desktops:
/// - `command`: a shell command line;
/// - `launch`: a `.desktop` file path or id (from the app picker);
/// - `native`: a desktop action, the value is the backend's own id for it
///   (COSMIC: the RON action such as `Focus(Left)` or `System(LockScreen)`;
///   KDE: `component<US>action-id` of a kglobalaccel action, US = \u001f).
library;

import 'catalog_model.dart' show DesktopId;
import 'context.dart';
import 'shortcuts_cosmic.dart';
import 'shortcuts_kde.dart';

/// The separator inside a KDE `native` value: `component\u001faction`.
const kdeNativeSep = '\u001f';

abstract interface class NativeShortcuts {
  /// Which desktop this is (`kde` or `cosmic`), also the `origin` of its default shortcuts.
  String get id;

  /// The desktop's shortcuts as they are now, WITHOUT the ones Maprisma Settings wrote
  /// (those come from shortcuts.json). Each entry:
  /// `combo` (makeShortcutCombo), `description`, `action_kind` (`command`/`launch`/`native`/`builtin`),
  /// `action_value`, `summary`, `file`, `origin` (`kde`/`cosmic` for the desktop's defaults,
  /// `user` for the user's own), `source_label` (e.g. `KDE`, `KWin`, `COSMIC`, `Custom`).
  /// A default the user switched off in the desktop's own settings is left out.
  Future<List<Map<String, dynamic>>> read();

  /// Write [state] (normalized `custom` / `overrides` / `disabled`) into the desktop's store and
  /// make it live. Writing the same state twice changes nothing. Entries Maprisma Settings wrote
  /// earlier that are not in [state] any more are removed, and whatever they had replaced comes
  /// back. Throws RouteError when the desktop refuses; the caller then applies the old state.
  Future<void> apply(Map<String, dynamic> state);

  /// Run an action once for the Test button (`command`, `launch` or `native`).
  Future<void> test(String kind, String value);

  /// Whether [value] is a `native` action this backend knows.
  bool validNative(String value);

  /// Stop the desktop's global shortcuts while the key-capture dialog is open, so a pressed
  /// chord reaches the dialog. Returns whether capturing is on.
  Future<bool> capture(bool enabled);

  /// Built-in actions for the "Action" picker: `{id, label, category, kind, value}` with
  /// kind `native` (or `command`). Categories as in `editableShortcutCategories`.
  List<Map<String, String>> builtinActions();
}

typedef NativeShortcutsFactory = NativeShortcuts? Function(Ctx ctx);

/// The backend for the running desktop, or null on Hyprland (Lua) and unknown desktops.
NativeShortcuts? defaultNativeShortcuts(Ctx ctx) => switch (ctx.desktop) {
      DesktopId.cosmic => CosmicShortcuts(ctx),
      DesktopId.kde => KdeShortcuts(ctx),
      _ => null,
    };

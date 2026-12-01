# Port of the Settings Manager plugin review (1.5.1–1.5.3) → Maprisma Settings 0.14.1

Source: `omarchy-settings-manager` 29d544c..20b1e81 (agy rounds 1–3, CLEAN on 20b1e81), plus the
Lows that stayed open there. Each finding was first checked against the Dart/Flutter code.

| Finding (plugin) | Maprisma Settings | Where |
|---|---|---|
| High: `o.bind { launch = }` target not shell-quoted (Omarchy's `o.launch` runs `"uwsm-app -- " .. target` through a shell; `$()` in a file name ran) | **Applied**: same flaw | `shortcuts.dart` `_dispatcherLua` |
| Bare program path from "Add shortcut" became a raw shell command | **Applied**: AppImages without a .desktop file (`exec == program`) | `syntheticShortcutTarget` (core), `shortcuts_page.dart` initial-app fallback |
| Settings Manager path in the built-in action unquoted | Not applicable: Maprisma targets already use `shellQuote` | — |
| Plugin ids must start alphanumeric | **Applied**: `omarchy-shell shell toggle $pid` took ids like `-q` | `listOmarchyPluginTargets` (`_pluginIdRe`) |
| Hook markers sharing a prefix hid/removed each other | **Applied** (one marker here, exact end match now; needed for rollback removal) | `hasShortcutsHookMarker`, `_ensureHook` |
| Save rollback incomplete (new hook stayed, missing file rewritten as empty, no rollback when configerrors failed, writes not rolled back on error) | **Applied** | `_saveAndApply`, `_rollback`, `_removeHook` |
| Unreadable existing file stops the save | Already so: `readAsStringSync` throws before any write | — |
| desktop-id aliases (dir_fd, hashed names) | Not applicable: no alias folder in Maprisma | — |
| `²` crashed the Shortcuts page (`isdigit` vs `int()`) | Not applicable as such (Dart `\d` and `int.parse` are ASCII only); the Dart analogue, `int.parse` overflow on a huge `for` bound in hyprland.lua, **applied** | `parseHelperLuaBindings` (`int.tryParse`) |
| Unlowerable Omarchy expression handed to the shell in two-step submaps (e.g. `{ ipc = "$(…)" }`) / single binds | **Applied**: comment in submaps, no-op `"true"` in `o.bind` | `_twoStepExecLua`, `_dispatcherLua` |
| Workspace-mode write errors abort apply_all; `_ws_key` length | Not applicable: presets are delegated to `workspaces.set` of the Workspace Presets service | — |
| ASCII digits in the loopback HTTP probe | Not applicable: Dart `int.tryParse` accepts ASCII only | — |
| README capability notes | Not applicable (no README; metainfo release notes updated) | — |
| Open Low: no file cap in `list_desktop_apps` | **Applied**: `maxDesktopFilesPerDir` = 4000 | `listDesktopApps` |
| Open Low: unchecked hyprctl geometry in `build_preset_lua` | Not applicable (no preset Lua here) | — |
| Open Low: single `os.write` in the workspace-mode writer | Not applicable (Dart `atomicWrite`) | — |
| Open Low: relative `XDG_STATE_HOME` accepted | Not applicable: `Paths.fromEnvironment` ignores relative XDG values | — |

Tests: `packages/maprisma_manager_core/test/review_port_0141_test.dart` (hostile file names run through
`/bin/sh`, `{ ipc = "$(touch pwned)" }`, rejected save, failing configerrors, `-q` plugin id, 4 050
.desktop files, 23-digit loop bound). New string "hyprctl configerrors failed" in all 8 catalogs.

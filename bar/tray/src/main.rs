// Maprisma Settings' (formerly Maprisma Manager) icon in the system tray of KDE and Maprisma Shell
// (a StatusNotifierItem with a dbusmenu). A click opens Maprisma Settings when it is closed or
// hidden and hides it when it is shown (`maprisma-settings --toggle`); the menu opens it on a page
// (`--page <page>`). Its title starts with "Maprisma", so the Maprisma Icons panel widget shows it
// among the others. Its item id ("maprisma-manager"), icon name and D-Bus name stay as they were:
// Maprisma Shell's bar.json and the KDE widget's lists name the icon by them.
mod model;
use maprisma_kit_tray::{Event, Look, MenuItem};
use model::Action;
use std::path::PathBuf;

const TITLE: &str = "Maprisma Settings";
const ICON: &str = "io.github.ubruckhaus.CosmicMaprismaManager-symbolic";
const BUS_NAME: &str = "io.github.ubruckhaus.CosmicMaprismaManager.Tray";

const TOOLTIP: &str = "Install, update and set up the Maprisma apps and the desktop";

/// The app's menu (with its actions) as the shared tray shows it.
fn menu_of(item: &model::Item) -> MenuItem {
    let entry = if item.separator { MenuItem::separator(item.id) } else { MenuItem::item(item.id, item.label.clone()) };
    entry.children(item.children.iter().map(menu_of).collect())
}

fn look() -> Look {
    Look {
        id: "maprisma-manager".into(),
        title: TITLE.into(),
        icon_name: ICON.into(),
        attention_icon_name: ICON.into(),
        tooltip_icon: ICON.into(),
        tooltip_title: TITLE.into(),
        tooltip_body: TOOLTIP.into(),
        menu: menu_of(&model::menu()),
        ..Default::default()
    }
}

/// What a click on the icon or a menu entry does.
fn action_of(event: Event) -> Option<Action> {
    match event {
        Event::Activate { .. } => Some(Action::Toggle),
        Event::SecondaryActivate { .. } => Some(Action::Open(None)),
        Event::Menu(id) => model::menu().activate(id),
        _ => None,
    }
}

/// MAPRISMA_MANAGER, the app next to this tray (the installed bundle's bin/), the link in
/// ~/.local/bin (the old name of an earlier install too), or one on PATH.
fn manager_bin() -> PathBuf {
    if let Some(path) = std::env::var_os("MAPRISMA_MANAGER") {
        return PathBuf::from(path);
    }
    if let Some(bundle) = std::env::current_exe().ok().and_then(|e| e.parent()?.parent().map(|p| p.to_path_buf())) {
        for name in ["maprisma-settings", "maprisma-manager"] {
            let app = bundle.join(name);
            if app.is_file() {
                return app;
            }
        }
    }
    let bin = PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".local/bin");
    for name in ["maprisma-settings", "maprisma-manager"] {
        if bin.join(name).exists() {
            return bin.join(name);
        }
    }
    PathBuf::from("maprisma-settings")
}

fn execute(action: Action) {
    let args: Vec<&str> = match action {
        Action::Toggle => vec!["--toggle"],
        Action::Open(None) => vec![],
        Action::Open(Some(page)) => vec!["--page", page],
        Action::Quit => return,
    };
    if let Ok(mut child) = tokio::process::Command::new(manager_bin())
        .args(args)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn()
    {
        // A second start hands its words to the running app and ends at once; reap it.
        tokio::spawn(async move {
            let _ = child.wait().await;
        });
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // One tray per session: a second one ends here. Registered now and whenever a watcher
    // (re)appears: Plasma or the shell starting after us, a panel restart.
    let Some((_tray, mut events)) = maprisma_kit_tray::start(BUS_NAME, look()).await? else {
        return Ok(());
    };
    while let Some(event) = events.recv().await {
        match action_of(event) {
            Some(Action::Quit) => return Ok(()),
            Some(action) => execute(action),
            None => {}
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn the_shared_menu_mirrors_the_apps() {
        let ours = model::menu();
        let shown = menu_of(&ours);
        // The root: id 0, enabled, no label (as the old tray served it).
        assert_eq!((shown.id, shown.enabled, shown.label.as_str()), (0, true, ""));
        assert_eq!(shown.children.len(), ours.children.len());
        for (a, b) in shown.children.iter().zip(&ours.children) {
            assert_eq!((a.id, a.label.as_str(), a.enabled), (b.id, b.label.as_str(), true));
            assert_eq!(a.kind == maprisma_kit_tray::Kind::Separator, b.separator);
        }
        // Clicks map to the same actions as before.
        assert_eq!(action_of(Event::Activate { x: 0, y: 0 }), Some(Action::Toggle));
        assert_eq!(action_of(Event::SecondaryActivate { x: 0, y: 0 }), Some(Action::Open(None)));
        assert_eq!(action_of(Event::Menu(1)), Some(Action::Open(None)));
        assert_eq!(action_of(Event::Menu(13)), Some(Action::Open(Some("bluetooth"))));
        assert_eq!(action_of(Event::Menu(4)), Some(Action::Quit));
        assert_eq!(action_of(Event::Menu(99)), None);
        assert_eq!(action_of(Event::Scroll { delta: 1, orientation: "vertical".into() }), None);
    }
    #[test]
    fn the_look_keeps_the_old_names() {
        let l = look();
        assert_eq!((l.id.as_str(), l.title.as_str(), l.icon_name.as_str()), ("maprisma-manager", TITLE, ICON));
        assert_eq!((l.attention_icon_name.as_str(), l.tooltip_icon.as_str()), (ICON, ICON));
        assert_eq!((l.tooltip_title.as_str(), l.tooltip_body.as_str()), (TITLE, TOOLTIP));
        assert_eq!(l.status, maprisma_kit_tray::Status::Active);
    }
}

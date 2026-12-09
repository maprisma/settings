// Maprisma Settings (formerly Maprisma Manager) for COSMIC: its icon in the panel. A click opens
// Maprisma Settings when it is
// closed or hidden and hides it when it is shown, in front or not (it may be installing
// something, so it is hidden, not closed).
//
// That is the app's own: `maprisma-settings --toggle` (single instance). The applet's id, icon name
// and D-Bus names keep "CosmicMaprismaManager": COSMIC's panel configuration lists the applet by
// that id, so a new id would drop the icon from the user's panel.
//
// The applet itself (panel size, padding, click on press, desktop fonts) is maprisma-kit-applet's.

use std::ffi::OsString;
use std::path::Path;

use maprisma_kit_applet::bar::{self, Bar, Face, Still};
use maprisma_kit_applet::programs::{self, Command};

const APP_ID: &str = "io.github.ubruckhaus.CosmicMaprismaManager";
const ICON: &str = "io.github.ubruckhaus.CosmicMaprismaManager-symbolic";

fn main() -> maprisma_kit_applet::cosmic::iced::Result {
    bar::run::<Settings>()
}

// MAPRISMA_MANAGER, or the link tools/install-local makes (the old name of an earlier install
// too), or one on PATH; its output goes nowhere.
fn toggle_command(home: &Path, env: impl Fn(&str) -> Option<OsString>) -> Command {
    let program = programs::find_local("MAPRISMA_MANAGER", &["maprisma-settings", "maprisma-manager"], home, env);
    Command::new(program, &["--toggle"]).quiet()
}

struct Settings;

impl Bar for Settings {
    const APP_ID: &'static str = APP_ID;
    const AUTOSIZE_ID: &'static str = "manager-autosize";
    const KEEP_FONTS: bool = true;
    type State = ();
    type Watch = Still<()>;

    fn face(_: &()) -> Face {
        Face::symbolic(ICON)
    }

    fn click(_: &()) {
        let _ = toggle_command(&programs::home(), |k| std::env::var_os(k)).spawn();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use maprisma_kit_applet::bar::TooltipAt;
    use std::path::PathBuf;

    #[test]
    fn looks_as_before() {
        assert_eq!(<Settings as Bar>::APP_ID, "io.github.ubruckhaus.CosmicMaprismaManager");
        assert_eq!(Settings::AUTOSIZE_ID, "manager-autosize");
        const { assert!(Settings::KEEP_FONTS, "desktop fonts at start and in view") };
        assert_eq!(Settings::TOOLTIP_AT, TooltipAt::PanelSide);
        let face = Settings::face(&());
        assert_eq!(face, Face { icon: "io.github.ubruckhaus.CosmicMaprismaManager-symbolic", symbolic: true, accent: false, badge: None });
        assert_eq!(Settings::tooltip(&()), None, "no tooltip");
    }

    #[test]
    fn click_runs_the_toggle() {
        let home = std::env::temp_dir().join(format!("settings-applet-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&home);
        let none = |_: &str| None;
        let c = toggle_command(&home, none);
        assert_eq!((c.program, c.args, c.quiet), (PathBuf::from("maprisma-settings"), vec!["--toggle".to_string()], true));
        std::fs::create_dir_all(home.join(".local/bin")).unwrap();
        std::fs::write(home.join(".local/bin/maprisma-manager"), "").unwrap();
        assert_eq!(toggle_command(&home, none).program, home.join(".local/bin/maprisma-manager"), "an earlier install");
        std::fs::write(home.join(".local/bin/maprisma-settings"), "").unwrap();
        assert_eq!(toggle_command(&home, none).program, home.join(".local/bin/maprisma-settings"));
        let env = |k: &str| (k == "MAPRISMA_MANAGER").then(|| OsString::from("/opt/m"));
        assert_eq!(toggle_command(&home, env).program, PathBuf::from("/opt/m"));
        std::fs::remove_dir_all(&home).unwrap();
    }
}

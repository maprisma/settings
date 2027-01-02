# Personalizing Maprisma Settings on Linux

Open **Overview** from System or press **Ctrl+K** and type the page name. You can pin Overview by right-clicking its sidebar entry.

## Themes and wallpapers

Go to **Theme → Discover Omarchy themes**. The gallery initially lists the full catalog. Scroll or search for a name, author or tag. **Download** adds a theme to your Maprisma library. Close the gallery, select its card and choose **Apply theme**. The catalog and previews are fetched from the Omarchy CDN. Downloads use the GitHub revision listed in the catalog.

Use the text icon beside a theme to preview text contrast and change its fonts or blur where supported. Reset clears overrides when you save. Use the slideshow icon on Wallpaper to select a rotation interval from 5 to 120 minutes, or turn it off. Automatic rotation uses the Maprisma Theme applet.

Choose **Wallpaper** from a theme or in the sidebar. Click a picture for a larger preview. Use the wallpaper icon to set the picture. For another theme, this saves your choice for its next application. To switch immediately, open the picture menu and select **Apply theme and wallpaper**.

You can import files, paste pictures, search Wallhaven, create a theme from a picture, or hide and restore pictures. For deletable images, removal asks for confirmation and offers Undo. Workspace assignments are shared with Maprisma Theme. Run its applet for automatic switching. Desktop integration depends on the active desktop and its available helpers.

Settings uses the Maprisma Theme library under the XDG configuration directory. It doesn't overwrite the separate Omarchy plugin library. The installed Maprisma Theme command remains available for desktop integration. Without that command, Settings uses the embedded engine.

## Storage

Expand or collapse each drive in **Storage & System**. The header measures usage across filesystems that provide figures. It counts multiple mounts of one partition once. Locked and unmounted volumes without usage figures are excluded.

## Updates

The update icon on an app row starts an update in Settings. Clicking elsewhere on the row opens the app or its details. Before updating a running Maprisma app, finish pending work, including any outgoing mail. Confirm the stop when prompted. Settings only attempts to reopen a previously running window after a successful update. A tray alone does not open a window. System packages use their package manager’s own workflow.

On **Plugins**, select **Check Omarchy plugins for updates**. This explicitly contacts GitHub for installed public HTTPS repositories. Only a clean checkout with a verified newer default-branch revision within the last 100 commits receives the update indicator. Unavailable, modified or divergent repositories are reported separately. Confirm installation to run Omarchy’s updater. Settings does not automatically install other apps or plugin updates.

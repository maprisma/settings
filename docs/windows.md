# Maprisma Settings on Windows

Extract the entire Windows x64 ZIP into a permanent folder and open
`maprisma_settings.exe`. Keep the DLLs and `data` folder next to it.
The shortcut button in the header adds Settings to the Start menu or desktop.
Moving the extracted folder later can break those shortcuts.

## Checking for updates

Open **Maprisma Settings updates** in the window header to check Settings
itself and choose how often it should check automatically. When a new build
is available, use the update button and follow the prompts.

In **Maprisma**, use **Check for updates now** to refresh the app list
immediately. Settings looks for the newest stable Windows x64 ZIP, so a newer
Linux-only release does not hide a Windows update. If GitHub is unavailable,
Settings labels the catalog as potentially out of date and checks the package
online again before installation.

## Managing apps

- Use **Maprisma** to install public Windows x64 releases. Settings checks the
  downloaded ZIP against the SHA-256 digest in the release metadata.
- Open **Local apps and backups** to link an existing portable copy. A linked
  app stays in its original folder. Linking does not give Settings control over
  its files.
- **Update all** lists the managed apps it can update. Close them before
  confirming. Restoring a backup pauses automatic updates for that app.
- Removing a managed installation moves its directory to Backups. Check
  available storage periodically. Backups are retained until you remove them.
- Update notifications are optional. Settings checks hourly while running,
  including when minimized. Closing Settings stops these checks.

## Building and verifying

Use the Flutter stable SDK selected in `.github/workflows/windows-release.yml`,
Visual Studio with the C++ desktop workload, a Windows SDK and Git.
From the repository root in PowerShell, run the following command.

```powershell
./tools/build-windows.ps1
```

This runs native shortcut tests and the Windows Flutter tests before building.
The ZIP and SHA-256 file are in `flutter_app/build`. Use `-BundleOnly` to
repackage an existing release build after checking that its version matches
the Flutter manifest. For a release, build from a clean checkout.

## Release checks

Branch builds produce test artifacts. They do not publish a release.
Complete Linux and Windows review before bumping versions or tagging.
The release workflow verifies the published stable tag against the app,
Dart core, bar packages and lockfiles. It only attaches Windows files to an
existing release after both builds pass. It never replaces existing assets.

Run `python tools/check-release.py --tag <tag>` with Python 3.11 or newer
before publishing. The Linux release also needs its matching AppStream entry.

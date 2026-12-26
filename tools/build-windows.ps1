param([switch]$BundleOnly,[switch]$WithInstaller)
$ErrorActionPreference = 'Stop'
function Invoke-SettingsFlutter([string[]]$Arguments) {
  & flutter @Arguments
  if ($LASTEXITCODE -ne 0) { throw "flutter $Arguments failed with $LASTEXITCODE" }
}

Push-Location (Join-Path $PSScriptRoot '../flutter_app')
try {
  if (!$BundleOnly) {
    & "$PSScriptRoot/test-shortcuts.ps1"
    $trayTest = Join-Path $env:TEMP "tray-test-$([guid]::NewGuid()).exe"
    try {
      & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:exe /main:TrayTest /codepage:65001 /reference:System.Web.Extensions.dll "/out:$trayTest" windows\runner\Tray.cs windows\runner\TrayMenu.cs windows\test\TrayTest.cs
      if ($LASTEXITCODE) { throw 'Cannot compile tray tests' }
      & $trayTest
      if ($LASTEXITCODE) { throw 'Tray tests failed' }
    } finally {
      Remove-Item -LiteralPath $trayTest -ErrorAction SilentlyContinue
    }
    Invoke-SettingsFlutter @('pub', 'get', '--enforce-lockfile')
    Invoke-SettingsFlutter @('test', '--no-pub', '--reporter', 'expanded')
    Invoke-SettingsFlutter @('build', 'windows', '--release', '--no-pub')
  }

  $release = 'build/windows/x64/runner/Release'
  $exe = Get-Item -LiteralPath "$release/maprisma_settings.exe"
  $fullVersion = $exe.VersionInfo.ProductVersion
  $manifest = Get-Content -LiteralPath pubspec.yaml -Raw
  if ($manifest -notmatch '(?m)^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$') { throw 'Invalid Settings version' }
  $version = $Matches[1]
  $build = $Matches[2]
  if ($fullVersion -ne "$version+$build") { throw "Rebuild required. Executable $fullVersion differs from pubspec.yaml" }
  $metadata = @{app_name='Maprisma Settings';package_name='maprisma_manager';version=$version;build_number=$build}
  $metadataFile = Join-Path $exe.DirectoryName 'data/flutter_assets/version.json'
  [IO.File]::WriteAllText($metadataFile, ($metadata | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
  Copy-Item -LiteralPath ../LICENSE -Destination "$release/LICENSE.txt" -Force

  $name = 'Maprisma-Settings-Windows-x64.zip'
  $out = Join-Path $PWD.Path "build/$name"
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $temporary = "$out.$([guid]::NewGuid()).tmp"
  try {
    [IO.Compression.ZipFile]::CreateFromDirectory($exe.DirectoryName, $temporary)
    $archive = [IO.Compression.ZipFile]::OpenRead($temporary)
    try {
      $files = $archive.Entries | ForEach-Object { $_.FullName.Replace('\','/') }
      foreach ($required in @($exe.Name, 'MaprismaTray.exe', 'flutter_windows.dll', 'file_selector_windows_plugin.dll',
          'url_launcher_windows_plugin.dll', 'data/app.so', 'data/icudtl.dat',
          'data/flutter_assets/version.json', 'LICENSE.txt')) {
        if ($files -notcontains $required) { throw "Missing $required in $name" }
      }
    } finally { $archive.Dispose() }
    Move-Item -LiteralPath $temporary -Destination $out -Force
  } finally {
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary }
  }
  $hash = (Get-FileHash -LiteralPath $out -Algorithm SHA256).Hash.ToLowerInvariant()
  [IO.File]::WriteAllText("$out.sha256", "$hash  $name`n", [Text.Encoding]::ASCII)
  Write-Output "Verified $name ($fullVersion) SHA-256 $hash"

  if ($WithInstaller) {
    & "$PSScriptRoot/../packaging/windows/build-installer.ps1" -Version $version -SourceDir $exe.DirectoryName -OutputDir (Join-Path $PWD.Path 'build')
  }
} finally { Pop-Location }

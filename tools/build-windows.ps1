param([switch]$BundleOnly)
$ErrorActionPreference = 'Stop'
function Invoke-SettingsFlutter([string[]]$Arguments) {
  & flutter @Arguments
  if ($LASTEXITCODE -ne 0) { throw "flutter $Arguments failed with $LASTEXITCODE" }
}

Push-Location (Join-Path $PSScriptRoot '../flutter_app')
try {
  if (!$BundleOnly) {
    & "$PSScriptRoot/test-shortcuts.ps1"
    Invoke-SettingsFlutter @('pub', 'get', '--enforce-lockfile')
    $tests = @(Get-ChildItem -LiteralPath test -Filter 'windows_*_test.dart' -File | ForEach-Object { "test/$($_.Name)" })
    if (!$tests.Count) { throw 'No Windows test files found' }
    Invoke-SettingsFlutter (@('test', '--no-pub', '--reporter', 'expanded') + $tests)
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
      foreach ($required in @($exe.Name, 'flutter_windows.dll', 'file_selector_windows_plugin.dll',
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
} finally { Pop-Location }

$ErrorActionPreference = 'Stop'
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$installation = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$installation) { throw 'MSVC x64 build tools not found' }
$vcvars = Join-Path $installation 'VC/Auxiliary/Build/vcvars64.bat'
$source = (Resolve-Path "$PSScriptRoot/../flutter_app/windows").Path
$work = New-Item -ItemType Directory -Path (Join-Path $env:TEMP "settings-test-$([guid]::NewGuid())")
Push-Location $work.FullName
try {
  & cmd.exe /d /c "call `"$vcvars`" >nul && cl /nologo /std:c++17 /EHsc `"$source\test\app_links_test.cpp`" `"$source\runner\app_links.cpp`" ole32.lib uuid.lib"
  if ($LASTEXITCODE) { throw 'Cannot compile shortcut tests' }
  & ./app_links_test.exe
  if ($LASTEXITCODE) { throw 'Shortcut tests failed' }
} finally {
  Pop-Location
  foreach ($file in 'app_links.obj','app_links_test.obj','app_links_test.exe') {
    Remove-Item -LiteralPath (Join-Path $work.FullName $file) -ErrorAction SilentlyContinue
  }
  if (!(Get-ChildItem -LiteralPath $work.FullName -Force)) { Remove-Item -LiteralPath $work.FullName }
}

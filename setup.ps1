# Builds OBS Fleet from this folder, installs it, and removes everything the build needed.
#   powershell -ExecutionPolicy Bypass -File setup.ps1          install or update
#   powershell -ExecutionPolicy Bypass -File setup.ps1 -Keep    the same, but keep the build files
#
# The build uses node_modules/, out/ and release/. They are deleted only after the
# new program has opened its window and shown its pages. If anything fails they stay, so a second try is quick. Node is used
# if you have it. If not, a temporary copy is downloaded into .setup/.
# Your instances, recordings and settings are kept elsewhere and are not touched.
param([switch]$Keep)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue' # the progress bar makes downloads many times slower

function Die($why) { Write-Host "`nNot installed: $why" -ForegroundColor Red; exit 1 }
function Step($what) { Write-Host "`n== $what" }
trap { Die $_ }

if ($env:OS -ne 'Windows_NT') { Die 'this script is for Windows. On Mac and Linux use: sh setup.sh' }
Set-Location -LiteralPath $PSScriptRoot
if (-not (Test-Path 'electron.vite.config.ts')) { Die 'run this from the OBS Fleet source folder' }
$work = Join-Path $PSScriptRoot '.setup' # everything this script downloads
New-Item -ItemType Directory -Force $work | Out-Null
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$version = (Get-Content package.json -Raw | ConvertFrom-Json).version
$dir = Join-Path $env:LOCALAPPDATA 'Programs\OBS Fleet'
$exe = Join-Path $dir 'OBS Fleet.exe'
if (Get-Process -Name 'OBS Fleet' -ErrorAction SilentlyContinue) { Die 'OBS Fleet is open. Close it, then run this again' }

# --- Node ---------------------------------------------------------------------------------
$env:npm_config_cache = Join-Path $work 'npm'
$env:npm_config_update_notifier = 'false'
$node = Get-Command node -ErrorAction SilentlyContinue
if (-not $node -or [version]("$(& $node.Source --version)".TrimStart('v')) -lt [version]'22.0') {
  $folder = Join-Path $work 'node'
  if (-not (Test-Path -LiteralPath (Join-Path $folder 'node.exe'))) {
    Step 'Downloading a temporary copy of Node'
    $cpu = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
    $from = 'https://nodejs.org/dist/latest-v24.x'
    if ("$((Invoke-WebRequest -UseBasicParsing "$from/SHASUMS256.txt").Content)" -notmatch "(node-v[0-9.]+-win-$cpu)\.zip") { Die 'Node could not be downloaded' }
    $name = $Matches[1]
    $zip = Join-Path $work 'node.zip'
    Invoke-WebRequest -UseBasicParsing "$from/$name.zip" -OutFile $zip
    if (Test-Path -LiteralPath (Join-Path $work $name)) { Remove-Item -LiteralPath (Join-Path $work $name) -Recurse -Force }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $work)
    Move-Item -LiteralPath (Join-Path $work $name) $folder
    Remove-Item -LiteralPath $zip
  }
  $env:PATH = "$folder;$env:PATH"
}

# --- Build and test -----------------------------------------------------------------------
$env:electron_config_cache = Join-Path $work 'electron'
$env:ELECTRON_BUILDER_CACHE = Join-Path $work 'electron-builder'
$env:CSC_IDENTITY_AUTO_DISCOVERY = 'false'
Step "Building and testing version $version"
npm.cmd ci --no-audit --no-fund --loglevel=error
if ($LASTEXITCODE) { Die 'the packages could not be installed' }
npm.cmd test --silent
if ($LASTEXITCODE) { Die 'a test failed. An older version, if any, is unchanged' }
npm.cmd run build --silent
if ($LASTEXITCODE) { Die 'the build failed' }
if (Test-Path -LiteralPath release) { Remove-Item -LiteralPath release -Recurse -Force }
npx.cmd --no-install electron-builder --dir --publish never
if ($LASTEXITCODE) { Die 'the program could not be put together' }
$built = @(Get-ChildItem -Path release -Directory -Filter 'win*unpacked')[0].FullName

Step 'Testing it (its window opens for a moment)'
$env:OBSFLEET_SMOKE_TEST = '1'
$run = Start-Process -FilePath (Join-Path $built 'OBS Fleet.exe') -ArgumentList ('--user-data-dir="{0}"' -f (Join-Path $work 'profile')) -PassThru
$null = $run.Handle # without this the exit code is lost
if (-not $run.WaitForExit(90000)) { Stop-Process -InputObject $run -Force; Die 'the test did not finish. An older version, if any, is unchanged' }
$env:OBSFLEET_SMOKE_TEST = $null
if ($run.ExitCode) { Die 'the new program does not work here. An older version, if any, is unchanged' }

# --- Install and clean up -----------------------------------------------------------------
Step 'Installing'
if (Test-Path -LiteralPath "$dir.new") { Remove-Item -LiteralPath "$dir.new" -Recurse -Force }
New-Item -ItemType Directory -Force (Split-Path $dir) | Out-Null
Copy-Item -LiteralPath $built "$dir.new" -Recurse
if (@(Get-ChildItem -LiteralPath $built -Recurse -File).Count -ne @(Get-ChildItem -LiteralPath "$dir.new" -Recurse -File).Count) { Die 'the copy is not complete. An older version, if any, is unchanged' }
if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
Move-Item -LiteralPath "$dir.new" $dir
$link = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path ([Environment]::GetFolderPath('Programs')) 'OBS Fleet.lnk'))
$link.TargetPath = $exe
$link.Save()

if ($Keep) {
  Step 'Keeping the build files'
} else {
  Step 'Removing the build files and downloads'
  $old = @($work, 'node_modules', 'out', 'release') | Where-Object { Test-Path -LiteralPath $_ }
  $size = (Get-ChildItem -LiteralPath $old -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
  try {
    foreach ($o in $old) { Remove-Item -LiteralPath $o -Recurse -Force }
    Write-Host ('Freed {0:N0} MB' -f ($size / 1MB))
  } catch { Write-Host "Some build files are still in use. You can delete these yourself: $($old -join ', ')" }
}
if (Test-Path -LiteralPath .git -PathType Container) { git rev-parse HEAD | Set-Content -LiteralPath .git\setup-installed -Encoding Ascii }

Write-Host "`nOBS Fleet $version is installed. Open it from the Start menu."
exit 0

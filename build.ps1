# One-step local build of the shippable apps (double-click build.bat).
#
#   build.bat            Windows app + web page
#   build.bat windows    only the Windows app  -> export\windows\ + export\skin-sim-windows.zip
#   build.bat web        only the web page     -> export\web\
#
# The same steps as the GitHub workflows (.github/workflows/), on this PC:
#   Windows: SCons builds the release solver DLL with MSVC, Godot exports
#            the "Windows Desktop" preset (game data packed in the .exe).
#   Web:     Emscripten (C:\emsdk) compiles the solver to WebAssembly,
#            Godot exports the "Web" preset.
# Paths can be changed with environment variables GODOT and EMSDK_DIR.
# Written for Windows PowerShell 5.1 (always present) as well as PowerShell 7.

param([ValidateSet("all", "windows", "web")][string]$Target = "all")

$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot
Set-Location $Root

$Godot = if ($env:GODOT) { $env:GODOT } else { "C:\godot\Godot_v4.7.2-stable_win64_console.exe" }
$Emsdk = if ($env:EMSDK_DIR) { $env:EMSDK_DIR } else { "C:\emsdk" }
$GodotVersion = "4.7.2"

function Step($text) { Write-Host "`n==> $text" -ForegroundColor Cyan }

# Native programs report failure by exit code. Their stderr is just output
# (Windows PowerShell 5.1 would otherwise stop at the first line on stderr).
function Run($exe, [string[]]$arguments) {
    $ErrorActionPreference = "Continue"
    & $exe @arguments 2>&1 | ForEach-Object { "$_" }
    if ($LASTEXITCODE -ne 0) { throw "$exe failed (exit code $LASTEXITCODE)" }
}

function Require($path, $what) {
    if (-not (Test-Path $path)) { throw "$what not found at $path (see README)." }
}

# Licence notices that must ship with the app. Godot's own come from the
# internet; offline, the build still succeeds (with a warning).
function Copy-Licences($dir) {
    Copy-Item THIRD_PARTY_LICENSES (Join-Path $dir "THIRD_PARTY_LICENSES.txt")
    $base = "https://raw.githubusercontent.com/godotengine/godot/$GodotVersion-stable"
    try {
        Invoke-WebRequest "$base/LICENSE.txt" -OutFile (Join-Path $dir "GODOT_LICENSE.txt") -UseBasicParsing
        Invoke-WebRequest "$base/COPYRIGHT.txt" -OutFile (Join-Path $dir "GODOT_COPYRIGHT.txt") -UseBasicParsing
    } catch {
        Write-Warning "Could not download Godot's licence files (offline?). Add them before shipping."
    }
}

function Build-Windows {
    Step "Windows: release DLL (SCons + MSVC)"
    Run scons @("-j$env:NUMBER_OF_PROCESSORS", "target=template_release")

    Step "Windows: export with Godot"
    Require $Godot "Godot"
    $out = Join-Path $Root "export\windows"
    if (Test-Path $out) { Remove-Item $out -Recurse -Force }
    New-Item -ItemType Directory $out | Out-Null
    Run $Godot @("--headless", "--path", "game", "--export-release", "Windows Desktop", "../export/windows/skin-sim.exe")
    Require "$out\skin-sim.exe" "Exported skin-sim.exe"
    Require "$out\libskinsim.windows.template_release.x86_64.dll" "Exported solver DLL"
    Copy-Licences $out

    $zip = Join-Path $Root "export\skin-sim-windows.zip"
    if (Test-Path $zip) { Remove-Item $zip -Force }
    Compress-Archive -Path "$out\*" -DestinationPath $zip
    Write-Host "Windows app: $out  (zipped: $zip)" -ForegroundColor Green
}

function Build-Web {
    Step "Web: WebAssembly plugin (Emscripten)"
    Require "$Emsdk\emsdk_env.ps1" "Emscripten (emsdk)"
    # Puts emcc on PATH for this script only. Its chatter goes to the void.
    $ErrorActionPreference = "Continue"
    . "$Emsdk\emsdk_env.ps1" *> $null
    $ErrorActionPreference = "Stop"
    if (-not (Get-Command emcc -ErrorAction SilentlyContinue)) {
        throw "emcc not found after emsdk_env: run '$Emsdk\emsdk activate 4.0.20' once (see README)."
    }
    Run scons @("-j$env:NUMBER_OF_PROCESSORS", "platform=web", "threads=no", "target=template_release")

    Step "Web: export with Godot"
    Require $Godot "Godot"
    $out = Join-Path $Root "export\web"
    if (Test-Path $out) { Remove-Item $out -Recurse -Force }
    New-Item -ItemType Directory $out | Out-Null
    Run $Godot @("--headless", "--path", "game", "--export-release", "Web", "../export/web/index.html")
    Require "$out\index.pck" "Exported index.pck"
    Copy-Licences $out
    Write-Host "Web page: $out  (try it: python -m http.server -d export\web, then open localhost:8000)" -ForegroundColor Green
}

$start = Get-Date
if ($Target -in @("all", "windows")) { Build-Windows }
if ($Target -in @("all", "web")) { Build-Web }
Write-Host ("`nDone in {0:N0} s." -f ((Get-Date) - $start).TotalSeconds) -ForegroundColor Green

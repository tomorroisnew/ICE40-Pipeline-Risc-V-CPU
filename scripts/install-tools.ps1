<#
.SYNOPSIS
    Installs the FPGA and RISC-V toolchain this project needs on Windows.

.DESCRIPTION
    Installs:
      - OSS CAD Suite (YosysHQ): yosys, nextpnr-ice40, icestorm (icepack/iceprog),
        iverilog/vvp, gtkwave, verilator, sby, openFPGALoader
      - xPack GNU RISC-V Embedded GCC (riscv-none-elf-gcc, -as, -objcopy,
        -objdump, ...), to build test programs for the CPU
      - GNU make (winget package ezwinports.make)

    The tools' bin\ folders (and the suite's lib\) are appended to your *user*
    PATH, so new terminals (PowerShell, cmd, Git Bash) find them. Nothing else is
    changed globally. For OSS CAD Suite's full environment in one session, run
    <InstallRoot>\oss-cad-suite\environment.ps1 instead.

    Safe to re-run: a package that is already on the requested release is kept.

.PARAMETER InstallRoot
    Folder that will contain oss-cad-suite\ and riscv-none-elf-gcc\. Must not
    contain spaces (recommended by OSS CAD Suite). Default: C:\tools

.PARAMETER Release
    OSS CAD Suite release tag (e.g. 2026-12-14) or 'latest'. Default: latest

.PARAMETER GccRelease
    xPack RISC-V GCC release tag (e.g. v15.2.0-1) or 'latest'. Default: latest

.PARAMETER NoPath
    Don't modify the user PATH.

.PARAMETER SkipMake
    Don't install GNU make.

.PARAMETER SkipRiscvGcc
    Don't install the RISC-V GCC toolchain.

.PARAMETER Force
    Reinstall even if up to date, and replace install folders this script did
    not create.

.PARAMETER DryRun
    Only show what would be done.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts\install-tools.ps1

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts\install-tools.ps1 -DryRun
#>
[CmdletBinding()]
param(
    [string]$InstallRoot = 'C:\tools',
    [string]$Release = 'latest',
    [string]$GccRelease = 'latest',
    [switch]$NoPath,
    [switch]$SkipMake,
    [switch]$SkipRiscvGcc,
    [switch]$Force,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-* progress bars are very slow on PS 5.1
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Tar = Join-Path $env:SystemRoot 'System32\tar.exe'   # Windows' bsdtar (reads .tgz and .zip), not Git Bash's tar

function Write-Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }

# Add PATH entries that were saved to the registry after this terminal started
# (e.g. by winget or an earlier run of this script) to the current session.
function Update-SessionPath {
    $current = @($env:PATH -split ';' | Where-Object { $_ })
    foreach ($scope in 'Machine', 'User') {
        foreach ($entry in ([Environment]::GetEnvironmentVariable('Path', $scope) -split ';')) {
            if (-not $entry) { continue }
            $entry = [Environment]::ExpandEnvironmentVariables($entry)
            if ($current -notcontains $entry) { $current += $entry }
        }
    }
    $env:PATH = $current -join ';'
}

# winget exit codes that mean "nothing to do", not failure
$WingetAlreadyInstalled = @(
    -1978335189,   # 0x8A15002B: no applicable upgrade (already installed, up to date)
    -1978335135    # 0x8A150061: package already installed
)

# Look up a GitHub release asset and compare it with what is installed in $pkg.Dir.
function Resolve-Package($pkg) {
    Write-Step "Looking up $($pkg.Name) release '$($pkg.Release)'"
    if ($pkg.Release -eq 'latest') {
        $api = "https://api.github.com/repos/$($pkg.Repo)/releases/latest"
    } else {
        $api = "https://api.github.com/repos/$($pkg.Repo)/releases/tags/$($pkg.Release)"
    }
    $rel = Invoke-RestMethod -Uri $api -Headers @{ 'User-Agent' = 'fpga-tools-installer'; 'Accept' = 'application/vnd.github+json' }
    $asset = $rel.assets | Where-Object { $_.name -like $pkg.AssetPattern } | Select-Object -First 1
    if (-not $asset) { throw "$($pkg.Name) release $($rel.tag_name) has no asset matching '$($pkg.AssetPattern)'." }

    $sha = $null
    if ($asset.digest -and $asset.digest -like 'sha256:*') { $sha = $asset.digest.Substring(7).ToLower() }
    $marker = Join-Path $pkg.Dir '.installed-release'
    $installed = $null
    if (Test-Path -LiteralPath $marker) { $installed = (Get-Content -LiteralPath $marker -Raw).Trim() }
    $exists = Test-Path -LiteralPath $pkg.Dir
    if ($exists -and -not $installed -and -not $Force) {
        throw "'$($pkg.Dir)' already exists but was not installed by this script. Remove it, pick another -InstallRoot, or pass -Force to replace it."
    }

    $pkg | Add-Member -NotePropertyMembers @{
        Tag = $rel.tag_name; Asset = $asset; Sha = $sha; Marker = $marker
        Installed = $installed; Exists = $exists
        Needed = ($Force -or ($installed -ne $rel.tag_name))
    }
    Write-Host "  Release     : $($rel.tag_name)"
    Write-Host "  Package     : $($asset.name) ($([math]::Round($asset.size / 1MB)) MB)"
    Write-Host "  Install to  : $($pkg.Dir)"
    if ($installed) { Write-Host "  Installed   : $installed" }
}

# Download, verify and extract a resolved package into $pkg.Dir.
# The archive must contain exactly one top-level folder; its contents become $pkg.Dir.
function Install-Package($pkg) {
    if (-not $pkg.Needed) {
        Write-Step "$($pkg.Name) $($pkg.Installed) is already installed"
        return
    }
    New-Item -ItemType Directory -Force -Path $InstallRoot | Out-Null
    $archive = Join-Path $env:TEMP $pkg.Asset.name

    Write-Step "Downloading $($pkg.Asset.name)"
    & curl.exe -L --fail --retry 3 -o $archive $pkg.Asset.browser_download_url
    if ($LASTEXITCODE -ne 0) { throw "Download failed (curl exit code $LASTEXITCODE)." }

    if ($pkg.Sha) {
        Write-Step 'Verifying SHA-256'
        $actual = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLower()
        if ($actual -ne $pkg.Sha) {
            Remove-Item -LiteralPath $archive -Force
            throw "Checksum mismatch for $($pkg.Asset.name): expected $($pkg.Sha), got $actual. The download was deleted."
        }
    } else {
        Write-Warning "$($pkg.Name) publishes no checksum; skipping verification."
    }

    Write-Step 'Extracting (this takes a few minutes)'
    $staging = "$($pkg.Dir).partial"
    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force }
    New-Item -ItemType Directory -Path $staging | Out-Null
    & $Tar -xf $archive -C $staging
    if ($LASTEXITCODE -ne 0) { throw "Extraction failed (tar exit code $LASTEXITCODE)." }
    $top = @(Get-ChildItem -LiteralPath $staging -Directory)
    if ($top.Count -ne 1 -or -not (Test-Path -LiteralPath (Join-Path $top[0].FullName 'bin'))) {
        throw "Unexpected archive layout in $staging (expected one top-level folder containing bin\)."
    }

    if ($pkg.Exists) {
        Write-Step "Removing previous install ($($pkg.Installed))"
        Remove-Item -LiteralPath $pkg.Dir -Recurse -Force
    }
    Move-Item -LiteralPath $top[0].FullName -Destination $pkg.Dir
    Remove-Item -LiteralPath $staging -Recurse -Force
    Set-Content -LiteralPath $pkg.Marker -Value $pkg.Tag
    Remove-Item -LiteralPath $archive -Force
}

if ($InstallRoot -match '\s') {
    if (-not $Force) {
        throw "InstallRoot '$InstallRoot' contains a space. OSS CAD Suite recommends a path without spaces: pass another -InstallRoot (or -Force to use it anyway)."
    }
    Write-Warning "InstallRoot contains a space; some tools may misbehave."
}

# --- 1. Packages ---------------------------------------------------------------
$SuiteDir = Join-Path $InstallRoot 'oss-cad-suite'
$packages = @(
    [pscustomobject]@{
        Name = 'OSS CAD Suite'; Repo = 'YosysHQ/oss-cad-suite-build'; Release = $Release
        AssetPattern = 'oss-cad-suite-windows-x64-*.tgz'; Dir = $SuiteDir
        PathDirs = @((Join-Path $SuiteDir 'bin'), (Join-Path $SuiteDir 'lib'))
    }
)
if (-not $SkipRiscvGcc) {
    $GccDir = Join-Path $InstallRoot 'riscv-none-elf-gcc'
    $packages += [pscustomobject]@{
        Name = 'RISC-V GCC (xPack)'; Repo = 'xpack-dev-tools/riscv-none-elf-gcc-xpack'; Release = $GccRelease
        AssetPattern = 'xpack-riscv-none-elf-gcc-*-win32-x64.zip'; Dir = $GccDir
        PathDirs = @((Join-Path $GccDir 'bin'))
    }
}
foreach ($pkg in $packages) { Resolve-Package $pkg }
$pathDirs = @($packages | ForEach-Object { $_.PathDirs })

Update-SessionPath
$makeFound = [bool](Get-Command make -ErrorAction SilentlyContinue)

if ($DryRun) {
    Write-Step 'Dry run - planned actions:'
    foreach ($pkg in $packages) {
        if ($pkg.Needed) {
            Write-Host "  - download $($pkg.Asset.browser_download_url)"
            if ($pkg.Sha) { Write-Host "  - verify SHA-256 $($pkg.Sha)" }
            if ($pkg.Exists) { Write-Host "  - replace existing $($pkg.Dir)" }
            Write-Host "  - extract to $($pkg.Dir)"
        } else {
            Write-Host "  - $($pkg.Name) is up to date, keep it"
        }
    }
    if (-not $NoPath) { Write-Host "  - append to the user PATH (if missing): $($pathDirs -join ', ')" }
    if (-not $SkipMake) {
        if ($makeFound) { Write-Host '  - make already installed, keep it' }
        else { Write-Host '  - winget install ezwinports.make' }
    }
    return
}

# --- 2. Download, verify, extract ----------------------------------------------
foreach ($pkg in $packages) { Install-Package $pkg }

# GTK (gtkwave) needs its image-loader cache built once for this location
$LibDir = Join-Path $SuiteDir 'lib'
$pixbufQuery = Join-Path $LibDir 'gdk-pixbuf-query-loaders.exe'
if (Test-Path -LiteralPath $pixbufQuery) {
    $env:GDK_PIXBUF_MODULEDIR   = Join-Path $LibDir 'gdk-pixbuf-2.0\2.10.0\loaders'
    $env:GDK_PIXBUF_MODULE_FILE = Join-Path $LibDir 'gdk-pixbuf-2.0\2.10.0\loaders.cache'
    & $pixbufQuery --update-cache
}

# --- 3. PATH -------------------------------------------------------------------
$env:PATH = "$($pathDirs -join ';');$env:PATH"   # this session, for the checks below

if (-not $NoPath) {
    # Read the raw value so entries like %USERPROFILE%\... stay unexpanded
    $envKey   = Get-Item -LiteralPath 'HKCU:\Environment'
    $userPath = $envKey.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
    $entries  = @($userPath -split ';' | Where-Object { $_ -ne '' })
    $missing  = @($pathDirs | Where-Object { $entries -notcontains $_ })
    if ($missing.Count -gt 0) {
        Write-Step "Adding to user PATH: $($missing -join ', ')"
        $newPath = (@($entries) + $missing) -join ';'
        New-ItemProperty -LiteralPath 'HKCU:\Environment' -Name 'Path' -Value $newPath -PropertyType ExpandString -Force | Out-Null
    } else {
        Write-Step 'User PATH already contains the tools'
    }
    # Also notifies running programs that the environment changed
    [Environment]::SetEnvironmentVariable('OSS_CAD_SUITE', $SuiteDir, 'User')
}

# --- 4. GNU make -----------------------------------------------------------------
if (-not $SkipMake) {
    if ($makeFound) {
        Write-Step 'make is already installed'
    } elseif (Get-Command winget -ErrorAction SilentlyContinue) {
        Write-Step 'Installing GNU make (winget: ezwinports.make)'
        & winget install --id ezwinports.make --exact --source winget
        if ($LASTEXITCODE -ne 0 -and $WingetAlreadyInstalled -notcontains $LASTEXITCODE) {
            Write-Warning "winget exited with code $LASTEXITCODE; install make manually."
        }
        # winget puts make's folder (or its Links folder) on the user PATH: pick it up
        Update-SessionPath
        $env:PATH = "$env:PATH;$(Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links')"
    } else {
        Write-Warning 'winget not found: install GNU make manually (e.g. from https://sourceforge.net/projects/ezwinports/).'
    }
}

# --- 5. Check ----------------------------------------------------------------------
Write-Step 'Checking tools'
$tools = @('yosys', 'nextpnr-ice40', 'icepack', 'iverilog', 'vvp', 'gtkwave')
if (-not $SkipRiscvGcc) { $tools += 'riscv-none-elf-gcc', 'riscv-none-elf-objcopy' }
if (-not $SkipMake) { $tools += 'make' }
$ok = $true
foreach ($tool in $tools) {
    $cmd = Get-Command $tool -ErrorAction SilentlyContinue
    if ($cmd) {
        Write-Host ("  [ok]      {0,-24} {1}" -f $tool, $cmd.Source)
    } else {
        Write-Host ("  [missing] {0}" -f $tool) -ForegroundColor Yellow
        $ok = $false
    }
}
if (Get-Command yosys -ErrorAction SilentlyContinue) { cmd /c "yosys -V 2>&1" | Select-Object -First 1 }
if (-not $SkipRiscvGcc -and (Get-Command riscv-none-elf-gcc -ErrorAction SilentlyContinue)) {
    cmd /c "riscv-none-elf-gcc --version 2>&1" | Select-Object -First 1
}

Write-Host ''
if ($ok) {
    Write-Host 'Done. Open a NEW terminal so the PATH change takes effect.' -ForegroundColor Green
    Write-Host 'In VS Code, quit it completely (File > Exit) and reopen it: reloading the window keeps the old PATH.' -ForegroundColor Green
} else {
    Write-Host 'Finished with missing tools (see above).' -ForegroundColor Yellow
}
Write-Host 'make works from PowerShell, cmd or Git Bash (it uses Git for Windows'' sh for its commands).'

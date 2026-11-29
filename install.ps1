<#
.SYNOPSIS
    Cross-platform entry point for MiMo Code on native Windows.
.DESCRIPTION
    Delegates target selection and installation to the official MiMo Code
    PowerShell installer. Supports x64, ARM64 and AVX2 baseline builds.
.PARAMETER Version
    Install a specific version, for example 0.1.18.
.PARAMETER NoModifyPath
    Do not modify the user PATH.
.PARAMETER Uninstall
    Remove the standard MiMo Code binary and its exact user PATH entry.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install.ps1
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall
#>
param(
    [String] $Version,
    [Switch] $NoModifyPath,
    [Switch] $Uninstall
)

$ErrorActionPreference = 'Stop'
$IS_EXECUTED_FROM_IEX = ($null -eq $MyInvocation.MyCommand.Path)

function Exit-Install {
    param([Int] $Code = 1)
    if ($IS_EXECUTED_FROM_IEX) {
        $Global:LASTEXITCODE = $Code
        break
    }
    exit $Code
}

function Write-Err {
    param([String] $Message)
    Write-Host $Message -ForegroundColor Red
    Exit-Install 1
}

function Remove-PathEntry {
    param(
        [String] $PathValue,
        [String] $Target
    )
    $NormalizedTarget = $Target.TrimEnd('\')
    return (($PathValue -split ';' | Where-Object {
        $_ -and $_.Trim().TrimEnd('\') -ne $NormalizedTarget
    }) -join ';')
}

if (($PSVersionTable.PSVersion.Major) -lt 5) {
    Write-Err 'PowerShell 5 or later is required.'
}
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$InstallDir = Join-Path $env:USERPROFILE '.mimocode\bin'
$Binary = Join-Path $InstallDir 'mimo.exe'

if ($Uninstall) {
    if ($Version -or $NoModifyPath) {
        Write-Err '-Uninstall cannot be combined with installation options.'
    }

    if (Test-Path -LiteralPath $Binary) {
        Remove-Item -LiteralPath $Binary -Force
        Write-Host "Removed $Binary" -ForegroundColor Green
    } else {
        Write-Host "Not installed: $Binary"
    }

    $UserPath = [Environment]::GetEnvironmentVariable('PATH', 'User')
    if ($UserPath) {
        $UpdatedUserPath = Remove-PathEntry $UserPath $InstallDir
        if ($UpdatedUserPath -ne $UserPath) {
            [Environment]::SetEnvironmentVariable('PATH', $UpdatedUserPath, 'User')
        }
    }
    if ($env:PATH) {
        $env:PATH = Remove-PathEntry $env:PATH $InstallDir
    }
    Exit-Install 0
}

if (-not $Version -and $env:VERSION) {
    $Version = $env:VERSION
}
if ($Version -and $Version -notmatch '^v?\d+\.\d+(\.\d+)?$') {
    Write-Err "Invalid version: $Version"
}

$OfficialUrl = 'https://mimo.xiaomi.com/install.ps1'
$TmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "mimo-termux-install-$PID"
$OfficialPath = Join-Path $TmpDir 'install.ps1'
New-Item -ItemType Directory -Path $TmpDir -Force | Out-Null

try {
    Write-Host 'Downloading the official MiMo Code installer...'
    $CurlExe = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($CurlExe) {
        & $CurlExe -fSL --connect-timeout 15 --max-time 120 $OfficialUrl -o $OfficialPath
        if ($LASTEXITCODE -ne 0) { throw 'curl.exe failed to download the official installer.' }
    } else {
        Invoke-WebRequest -Uri $OfficialUrl -OutFile $OfficialPath -UseBasicParsing
    }

    if (-not (Test-Path -LiteralPath $OfficialPath) -or (Get-Item -LiteralPath $OfficialPath).Length -eq 0) {
        throw 'The downloaded official installer is empty.'
    }
    $null = [scriptblock]::Create([System.IO.File]::ReadAllText($OfficialPath))

    $ForwardArgs = @()
    if ($Version) { $ForwardArgs += @('-Version', $Version) }
    if ($NoModifyPath) { $ForwardArgs += '-NoModifyPath' }

    $PowerShellExe = (Get-Process -Id $PID).Path
    & $PowerShellExe -NoProfile -ExecutionPolicy Bypass -File $OfficialPath @ForwardArgs
    $Status = $LASTEXITCODE
    if ($Status -ne 0) {
        Remove-Item -LiteralPath $TmpDir -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host "Official installer failed with exit code $Status." -ForegroundColor Red
        Exit-Install $Status
    }
} catch {
    Remove-Item -LiteralPath $TmpDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Err "Official installer download or execution failed: $($_.Exception.Message)"
}
Remove-Item -LiteralPath $TmpDir -Recurse -Force -ErrorAction SilentlyContinue

if (-not (Test-Path -LiteralPath $Binary)) {
    Write-Err "Installation finished, but $Binary was not found."
}
$InstalledVersion = & $Binary --version 2>$null
if ($LASTEXITCODE -ne 0) {
    Write-Err "MiMo Code was installed but could not be executed: $Binary"
}
Write-Host "Installed: $InstalledVersion" -ForegroundColor Green
if (-not $NoModifyPath) {
    Write-Host 'If mimo is not found, open a new terminal to refresh PATH.'
}
Exit-Install 0

#Requires -Version 5.1
<#
.SYNOPSIS
    Jio STB Clean Home - Windows edition.

.DESCRIPTION
    Native PowerShell port of the Linux scripts. Same lab addresses, same task
    queue, same package list. Run it from an ordinary PowerShell window; it asks
    for administrator rights only for the two steps that need them (setup and
    cleanup).

.EXAMPLE
    .\windows\stb.ps1 setup
    .\windows\stb.ps1 start
    .\windows\stb.ps1 unlock
    .\windows\stb.ps1 clean
    .\windows\stb.ps1 cleanup

.NOTES
    Windows 10/11 with Docker Desktop (Linux containers) and an Ethernet port.
    Nothing here touches your Wi-Fi or your router.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('setup', 'start', 'stop', 'unlock', 'clean', 'verify', 'restore', 'connect', 'cleanup', 'doctor', 'next', 'help')]
    [string]$Action = 'help',

    [string]$InterfaceAlias = '',
    [string]$Target = '',
    [string]$DeviceId = '',
    [string]$AppsDir = '',
    [string]$Unit = '',
    [switch]$NoReboot,
    [switch]$ForceBackup,
    [switch]$NoInstall,
    [switch]$PauseOnExit,
    [switch]$QueueOnly,
    [switch]$WaitOnly,
    [switch]$Jhs,
    [int]$Wait = 360
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Paths and constants
# ---------------------------------------------------------------------------

$RepoRoot = Split-Path -Parent $PSScriptRoot
$VendorDir = Join-Path $RepoRoot 'vendor'
$GuideDir = Join-Path $VendorDir 'STB-Comprehensive-Guide'
$GuideDir = Join-Path $GuideDir 'Enable DeveloperOptions'
$TlsDir = Join-Path $GuideDir 'tls'
$ComposeFile = Join-Path $TlsDir 'docker-compose.yml'
$LauncherDir = Join-Path $VendorDir 'STB-Comprehensive-Guide'
$LauncherDir = Join-Path $LauncherDir 'Custom Launcher'
$LauncherApk = Join-Path $LauncherDir 'app-release.apk'
$LauncherConfig = Join-Path $LauncherDir 'config.json'
$StateDir = Join-Path $RepoRoot '.state'
$BackupRoot = Join-Path $StateDir 'backups'
$PackagesFile = Join-Path $RepoRoot 'packages.txt'
$AppsFile = Join-Path $RepoRoot 'apps.txt'
$NetworkStateFile = Join-Path $StateDir 'windows-network.json'
$HelperPidFile = Join-Path $StateDir 'windows-helper.pid'
$AcsScript = Join-Path $RepoRoot 'scripts\acs.py'
$ForgeChainScript = Join-Path $RepoRoot 'scripts\forge-emudhra-chain.py'
$JhsChainFile = Join-Path $StateDir 'jhs-forged-chain.pem'
$JhsModeFile = Join-Path $StateDir 'jhs-mode'

$NbiUrl = 'http://127.0.0.1:7557'
$StbIp = '192.168.10.2'
$LabIp = '192.168.10.1'
$FirewallName = 'Jio STB unlock'
# Absolute self path so NEXT_COMMAND works even when the agent cannot cd.
$SelfPath = '"' + $PSCommandPath + '"'

$script:Docker = $null
$script:Adb = $null
$script:PyExe = $null
$script:PyPre = @()

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------

function Write-Step([string]$Message) {
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Ok([string]$Message) {
    Write-Host "  ok $Message" -ForegroundColor Green
}

function Write-Note([string]$Message) {
    Write-Host "  !! $Message" -ForegroundColor Yellow
}

function Stop-WithError([string]$Message) {
    Write-Host "  xx $Message" -ForegroundColor Red
    if ($PauseOnExit) { Read-Host 'Press Enter to close' | Out-Null }
    exit 1
}

function Show-Help {
    @'
Jio STB Clean Home - Windows

  .\windows\stb.ps1 setup     Prepare the laptop (admin). Installs tools, pulls
                              the Docker images, opens the firewall on the
                              Ethernet port only, sets 192.168.10.1/24.
  .\windows\stb.ps1 start     Start GenieACS + the DHCP/DNS/TLS helper.
                              Add -Jhs for JHS-series (JioOS 2.0) boxes so the
                              helper serves the forged eMudhra TLS chain.
  .\windows\stb.ps1 unlock    Queue the ADB task and wait for the box. On
                              connect, make Developer Options + ADB persist.
  .\windows\stb.ps1 clean     Back up the box, install CleanYourTV v3.6.0,
                              uninstall the Jio/OTT packages, set stock
                              Settings, AdGuard DNS and sleep-off flags,
                              install optional apps, reboot and verify.
  .\windows\stb.ps1 verify    Re-check Home, Wi-Fi SSID, clock/date, Settings,
                              Tile Menu, AdGuard DNS and save screenshots.
  .\windows\stb.ps1 restore   Run the per-unit rollback.ps1 (or put the stock
                              launcher and packages back if no backup exists).
  .\windows\stb.ps1 connect   Connect ADB to the box over the LAN.
  .\windows\stb.ps1 stop      Stop the helper and containers (keep the network).
  .\windows\stb.ps1 cleanup   Stop everything and restore the laptop's network.
  .\windows\stb.ps1 doctor    Read-only check with a "next step" hint.
  .\windows\stb.ps1 next      Machine-readable state + next action (for agents).
  .\windows\stb.ps1 unlock -QueueOnly   Queue the task, then stop and tell you to reboot.
                              Add -Jhs to also extend USB.DebugValidityDate
                              (only after the user approves it).
  .\windows\stb.ps1 unlock -WaitOnly    Wait for port 5555 and connect (after the reboot).

Options:
  -InterfaceAlias "Ethernet"   Pick the adapter if auto-detect is wrong.
  -Target 192.168.10.2:5555    ADB address for clean/verify/restore/connect.
  -DeviceId <genieacs-id>      Skip the "wait for the box" step.
  -AppsDir <folder>            Folder with the optional APKs from apps.txt
                               (default: vendor\apps, or $env:APPS_DIR).
  -Unit <name>                 Backup folder name under .state\backups\ (default:
                               model + build; no serial is stored).
  -NoReboot                    Do not reboot after clean (run verify later).
  -ForceBackup                 Refresh the per-unit backup before cleaning.
  -NoInstall                   Do not install anything with winget.
  -Jhs                         Serve the forged eMudhra TLS chain (JHS boxes).
                              With unlock -QueueOnly, also queue the JHS
                              DebugValidityDate parameter (ask the user first).
  -Wait 360                    Seconds to wait for ADB after the cold boot.

The whole procedure is in README.md -> "Windows".
'@ | Write-Host
}

# ---------------------------------------------------------------------------
# Basic checks
# ---------------------------------------------------------------------------

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-WindowsHost {
    return ($env:OS -eq 'Windows_NT')
}

function Update-Path {
    # Append the registry PATH without dropping entries the current session
    # added (conda, mise, a shim directory). Replacing $env:PATH outright can
    # make a Python found moments ago stop resolving later in the run.
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @($env:PATH -split ';')
    if ($machine) { $parts += @($machine -split ';') }
    if ($user) { $parts += @($user -split ';') }

    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $clean = foreach ($p in $parts) { if ($p -and $seen.Add($p)) { $p } }
    $env:PATH = ($clean -join ';')
}

function Test-TcpPort([string]$ComputerName, [int]$Port, [int]$TimeoutMs = 800) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect($ComputerName, $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($iar)
        return $true
    }
    catch { return $false }
    finally { $client.Close() }
}

function Wait-TcpPort([string]$ComputerName, [int]$Port, [int]$Seconds = 120) {
    for ($i = 0; $i -lt $Seconds; $i++) {
        if (Test-TcpPort $ComputerName $Port) { return $true }
        Start-Sleep -Seconds 1
    }
    return $false
}

# ---------------------------------------------------------------------------
# Network adapter and lab address
# ---------------------------------------------------------------------------

function Find-WiredAdapter {
    param([string]$Alias)

    $all = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue |
        Where-Object { $_.MediaType -eq '802.3' -or $_.PhysicalMediaType -match '802\.3' })

    if ($Alias) {
        $match = @($all | Where-Object { $_.Name -eq $Alias -or $_.InterfaceDescription -eq $Alias })
        if ($match.Count -eq 0) {
            $match = @(Get-NetAdapter -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -eq $Alias -or $_.InterfaceDescription -eq $Alias })
        }
        if ($match.Count -gt 0) { return $match[0] }
        return $null
    }

    $up = @($all | Where-Object { $_.Status -eq 'Up' })
    if ($up.Count -gt 0) { return $up[0] }
    return $null
}

function Get-WiredAdapter {
    param([string]$Alias)

    $adapter = Find-WiredAdapter $Alias
    if ($adapter) { return $adapter }

    if ($Alias) {
        Stop-WithError "No network adapter named '$Alias'. Run: Get-NetAdapter"
    }

    $all = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue |
        Where-Object { $_.MediaType -eq '802.3' -or $_.PhysicalMediaType -match '802\.3' })
    if ($all.Count -gt 0) {
        $names = ($all | ForEach-Object { "'" + $_.Name + "'" }) -join ', '
        Stop-WithError "The Ethernet adapter $names has no cable. Plug the LAN cable into the laptop and into the box's LAN port."
    }

    Stop-WithError "No wired Ethernet adapter found. Plug in a USB-to-Ethernet adapter, or pass -InterfaceAlias 'Ethernet'."
}

function Test-LabAddress([string]$Alias) {
    $addr = @(Get-NetIPAddress -InterfaceAlias $Alias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -eq $LabIp })
    return ($addr.Count -gt 0)
}

function Save-NetworkState([string]$Alias) {
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    if (Test-Path $NetworkStateFile) { return }
    $ipif = Get-NetIPInterface -InterfaceAlias $Alias -AddressFamily IPv4 -ErrorAction SilentlyContinue

    $addresses = @(Get-NetIPAddress -InterfaceAlias $Alias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike '169.254.*' } |
        ForEach-Object {
            [pscustomobject]@{
                IPAddress    = $_.IPAddress
                PrefixLength = $_.PrefixLength
            }
        })

    $dns = @()
    $dnsInfo = Get-DnsClientServerAddress -InterfaceAlias $Alias -AddressFamily IPv4 -ErrorAction SilentlyContinue
    if ($dnsInfo) { $dns = @($dnsInfo.ServerAddresses) }

    $gateways = @()
    $ipConfig = Get-NetIPConfiguration -InterfaceAlias $Alias -ErrorAction SilentlyContinue
    if ($ipConfig) {
        $gateways = @($ipConfig.IPv4DefaultGateway | ForEach-Object { $_.NextHop })
    }

    $state = [pscustomobject]@{
        alias      = $Alias
        dhcp       = [string]$ipif.Dhcp
        addresses  = $addresses
        dns        = $dns
        gateways   = $gateways
    }

    $state | ConvertTo-Json -Depth 6 | Set-Content -Path $NetworkStateFile -Encoding UTF8
}

function Set-LabAddress([string]$Alias) {
    Write-Step "Putting $LabIp/24 on '$Alias' (lab address, not your router)"

    Save-NetworkState $Alias

    Set-NetIPInterface -InterfaceAlias $Alias -AddressFamily IPv4 -Dhcp Disabled -ErrorAction SilentlyContinue

    Get-NetIPAddress -InterfaceAlias $Alias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike '169.254.*' } |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue

    Get-NetRoute -InterfaceAlias $Alias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.DestinationPrefix -ne '255.255.255.255/32' } |
        Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue

    New-NetIPAddress -InterfaceAlias $Alias -IPAddress $LabIp -PrefixLength 24 -ErrorAction Stop | Out-Null
    Set-DnsClientServerAddress -InterfaceAlias $Alias -ResetServerAddresses -ErrorAction SilentlyContinue

    Start-Sleep -Seconds 1
    if (-not (Test-LabAddress $Alias)) {
        Stop-WithError "Could not put $LabIp/24 on '$Alias'. Is the cable plugged in?"
    }

    Write-Ok "'$Alias' is now $LabIp/24"
}

function Restore-NetworkState {
    $state = $null
    $alias = $InterfaceAlias

    if (Test-Path $NetworkStateFile) {
        try { $state = Get-Content -Raw $NetworkStateFile | ConvertFrom-Json } catch { $state = $null }
    }
    if ($state -and $state.alias) { $alias = $state.alias }
    if (-not $alias) {
        $wired = Find-WiredAdapter
        if ($wired) { $alias = $wired.Name }
    }
    if (-not $alias) {
        Write-Note "No Ethernet adapter found; nothing to restore."
        return
    }

    # Do not switch an adapter we never touched over to DHCP. With no saved
    # state and no lab address there is nothing of ours to undo.
    if (-not $state -and -not (Test-LabAddress $alias)) {
        Write-Note "Nothing to restore on '$alias' (no saved state and no lab address)."
        Remove-Item $NetworkStateFile -ErrorAction SilentlyContinue
        return
    }

    Get-NetIPAddress -InterfaceAlias $alias -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -eq $LabIp } |
        Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue

    if (-not $state -or $state.dhcp -eq 'Enabled') {
        Set-NetIPInterface -InterfaceAlias $alias -AddressFamily IPv4 -Dhcp Enabled -ErrorAction SilentlyContinue
        Set-DnsClientServerAddress -InterfaceAlias $alias -ResetServerAddresses -ErrorAction SilentlyContinue
        & ipconfig /renew $alias | Out-Null
        Write-Ok "DHCP re-enabled on '$alias'"
    }
    else {
        foreach ($addr in @($state.addresses)) {
            if (-not $addr -or -not $addr.IPAddress) { continue }
            New-NetIPAddress -InterfaceAlias $alias -IPAddress $addr.IPAddress -PrefixLength $addr.PrefixLength -ErrorAction SilentlyContinue | Out-Null
        }
        foreach ($gw in @($state.gateways)) {
            if (-not $gw) { continue }
            New-NetRoute -InterfaceAlias $alias -DestinationPrefix '0.0.0.0/0' -NextHop $gw -ErrorAction SilentlyContinue | Out-Null
        }
        if ($state.dns -and @($state.dns).Count -gt 0) {
            Set-DnsClientServerAddress -InterfaceAlias $alias -ServerAddresses @($state.dns) -ErrorAction SilentlyContinue
        }
        Write-Ok "Restored the previous static configuration on '$alias'"
    }

    Remove-Item $NetworkStateFile -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------
# Firewall
# ---------------------------------------------------------------------------

function Remove-FirewallRules {
    Get-NetFirewallRule -DisplayName "$FirewallName*" -ErrorAction SilentlyContinue |
        Remove-NetFirewallRule -ErrorAction SilentlyContinue
}

function Add-FirewallRules([string]$Alias) {
    Remove-FirewallRules
    New-NetFirewallRule -DisplayName "$FirewallName (UDP)" -Direction Inbound -Action Allow `
        -InterfaceAlias $Alias -Protocol UDP -LocalPort 67,53 -Profile Any -ErrorAction Stop | Out-Null
    New-NetFirewallRule -DisplayName "$FirewallName (TCP)" -Direction Inbound -Action Allow `
        -InterfaceAlias $Alias -Protocol TCP -LocalPort 80,8443,9443 -Profile Any -ErrorAction Stop | Out-Null
    Write-Ok "firewall opened on '$Alias' for DHCP, DNS, HTTP and TLS"
}

# ---------------------------------------------------------------------------
# Docker
# ---------------------------------------------------------------------------

function Get-DockerExe {
    $cmd = Get-Command docker -ErrorAction SilentlyContinue
    if ($cmd) {
        if ($cmd.Path) { return $cmd.Path }
        return $cmd.Source
    }

    $candidate = Join-Path $env:ProgramFiles 'Docker\Docker\resources\bin\docker.exe'
    if (Test-Path $candidate) { return $candidate }
    return $null
}

function Get-DockerDesktopExe {
    $candidates = @()
    if ($script:Docker) {
        $binDir = Split-Path -Parent $script:Docker
        $candidates += (Join-Path (Split-Path -Parent (Split-Path -Parent $binDir)) 'Docker Desktop.exe')
    }
    $candidates += @(
        (Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\DockerDesktop\Docker Desktop.exe'),
        (Join-Path $env:LOCALAPPDATA 'Docker\Docker Desktop.exe')
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    return $null
}

function Test-DockerReady {
    if (-not $script:Docker) { return $false }
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $script:Docker info 2>$null | Out-Null
        return ($LASTEXITCODE -eq 0)
    }
    finally {
        $ErrorActionPreference = $previous
    }
}

function Test-DockerLinux {
    if (-not (Test-DockerReady)) { return $false }
    $osType = (& $script:Docker info --format '{{.OSType}}' 2>$null | Out-String).Trim()
    return ($osType -eq 'linux')
}

function Install-WingetPackage([string]$Id) {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { return $false }
    Write-Step "Installing $Id with winget (this can take a few minutes)"
    & winget install --exact --id $Id --accept-package-agreements --accept-source-agreements --silent 2>&1 | Out-Host
    return ($LASTEXITCODE -eq 0)
}

function Ensure-Docker {
    $script:Docker = Get-DockerExe

    if (-not $script:Docker) {
        if ($NoInstall) {
            Stop-WithError "Docker Desktop is not installed. Install it from https://www.docker.com/products/docker-desktop/ and re-run."
        }
        if (-not (Install-WingetPackage 'Docker.DockerDesktop')) {
            Write-Note "winget reported a problem; checking whether Docker Desktop is usable anyway."
        }
        Update-Path
        $script:Docker = Get-DockerExe
    }

    if (-not $script:Docker) {
        Stop-WithError "docker.exe was not found after installation. Reopen PowerShell and re-run."
    }

    if (-not (Test-DockerReady)) {
        $desktop = Get-DockerDesktopExe
        if ($desktop) { Start-Process -FilePath $desktop | Out-Null }
        Write-Step "Waiting for Docker Desktop to start (the first launch can take a while)"
        for ($i = 0; $i -lt 80; $i++) {
            Start-Sleep -Seconds 3
            if (Test-DockerReady) { break }
        }
    }

    if (-not (Test-DockerReady)) {
        Stop-WithError "Docker Desktop is not running. Open it, finish its setup (enable WSL 2 if it asks), then re-run."
    }

    if (-not (Test-DockerLinux)) {
        Stop-WithError "Docker Desktop is set to Windows containers. Switch it to Linux containers and re-run."
    }

    & $script:Docker compose version 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Stop-WithError "The docker compose plugin is missing. Update Docker Desktop and re-run."
    }

    Write-Ok "Docker is ready (Linux containers)"
}

function Invoke-Docker([string[]]$DockerArgs) {
    if (-not $script:Docker) { $script:Docker = Get-DockerExe }
    if (-not $script:Docker) { Stop-WithError 'docker.exe was not found. Run: .\windows\stb.ps1 setup' }
    # Send docker's own output to the host so only the exit code is returned.
    # Without the redirect the function emits docker's stdout ahead of the code
    # and `$rc -ne 0` becomes true whenever docker prints anything.
    & $script:Docker @DockerArgs | Out-Host
    return $LASTEXITCODE
}

function Start-Compose {
    $rc = Invoke-Docker @('compose', '-f', $ComposeFile, 'up', '-d')
    if ($rc -ne 0) {
        Stop-WithError "docker compose up failed. Is Docker Desktop running with Linux containers?"
    }
}

function Stop-Compose {
    if (-not $script:Docker) { $script:Docker = Get-DockerExe }
    if (-not $script:Docker) { return }
    Invoke-Docker @('compose', '-f', $ComposeFile, 'down') | Out-Null
}

# ---------------------------------------------------------------------------
# Python and ADB
# ---------------------------------------------------------------------------

function Find-Python {
    $candidates = @()
    if (Get-Command py -ErrorAction SilentlyContinue) { $candidates += ,@('py', '-3') }
    if (Get-Command python -ErrorAction SilentlyContinue) { $candidates += ,@('python') }
    if (Get-Command python3 -ErrorAction SilentlyContinue) { $candidates += ,@('python3') }

    foreach ($candidate in $candidates) {
        $exe = $candidate[0]
        $pre = @()
        if ($candidate.Count -gt 1) { $pre = @($candidate[1..($candidate.Count - 1)]) }

        & $exe @pre -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' 2>$null
        if ($LASTEXITCODE -ne 0) { continue }

        & $exe @pre -c 'import Crypto.Cipher.AES' 2>$null
        $hasAes = ($LASTEXITCODE -eq 0)

        # Store the full path: a later Update-Path must not make a bare name
        # resolve to a different interpreter.
        $resolved = $exe
        $found = Get-Command $exe -ErrorAction SilentlyContinue
        if ($found -and $found.Source) { $resolved = $found.Source }

        return [pscustomobject]@{ Exe = $resolved; Pre = $pre; HasAes = $hasAes }
    }
    return $null
}

function Ensure-Python {
    $python = Find-Python

    if (-not $python -and -not $NoInstall) {
        foreach ($id in @('Python.Python.3.12', 'Python.Python.3.13')) {
            Install-WingetPackage $id | Out-Null
            Update-Path
            $python = Find-Python
            if ($python) { break }
        }
    }

    if (-not $python) {
        Stop-WithError "Python 3 not found. Install it with: winget install --exact --id Python.Python.3.12"
    }

    if (-not $python.HasAes) {
        Write-Step "Installing pycryptodome for $($python.Exe)"
        & $python.Exe @($python.Pre) -m pip install --user --quiet pycryptodome
        if ($LASTEXITCODE -ne 0) {
            & $python.Exe @($python.Pre) -m pip install --user pycryptodome
        }
        $python = Find-Python
    }

    if (-not $python -or -not $python.HasAes) {
        Stop-WithError "pycryptodome is required. Run: python -m pip install --user pycryptodome"
    }

    $script:PyExe = $python.Exe
    $script:PyPre = @($python.Pre)
    Write-Ok "Python: $($script:PyExe) $($script:PyPre -join ' ') (pycryptodome ok)"
}

# Read one package group from packages.txt. The same file feeds the Unix
# scripts, so clean/restore cannot drift between platforms.
function Get-BoxPackages([string]$Group) {
    if (-not (Test-Path $PackagesFile)) {
        Stop-WithError "Missing package list: $PackagesFile"
    }
    foreach ($line in Get-Content -Path $PackagesFile) {
        $fields = $line.Trim() -split '\s+'
        if ($fields.Count -ge 2 -and $fields[0] -eq $Group) { $fields[1] }
    }
}

# Run scripts/acs.py. The GenieACS queue logic (wait/clear/queue) lives there
# and is shared with the Unix scripts. -Quiet lets the caller handle a failure
# (the unlock wait prints its own power-cycle instruction).
function Invoke-Acs([string[]]$AcsArgs, [switch]$Quiet) {
    if (-not $script:PyExe) { Ensure-Python }

    $all = @()
    if ($script:PyPre) { $all += $script:PyPre }
    $all += @($AcsScript) + $AcsArgs

    $output = & $script:PyExe @all 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        if ($Quiet) { return $null }
        Stop-WithError ("acs.py failed: " + (($output | Out-String).Trim()))
    }
    return $output
}

function Resolve-Adb {
    Update-Path
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    $candidates = @()
    $candidates += (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe')
    $candidates += (Join-Path $env:ProgramFiles 'platform-tools\adb.exe')

    $wingetRoot = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path $wingetRoot) {
        Get-ChildItem -Path $wingetRoot -Directory -Filter 'Google.PlatformTools*' -ErrorAction SilentlyContinue |
            ForEach-Object { $candidates += (Join-Path $_.FullName 'platform-tools\adb.exe') }
    }

    foreach ($candidate in $candidates) {
        if (Test-Path $candidate) { return $candidate }
    }
    return $null
}

function Ensure-Adb {
    $script:Adb = Resolve-Adb

    if (-not $script:Adb -and -not $NoInstall) {
        Install-WingetPackage 'Google.PlatformTools' | Out-Null
        Update-Path
        $script:Adb = Resolve-Adb
    }

    if (-not $script:Adb) {
        Stop-WithError "adb not found. Install Android Platform Tools: winget install --exact --id Google.PlatformTools"
    }

    Write-Ok "adb: $($script:Adb)"
}

function Ensure-Tools {
    Ensure-Python
    Ensure-Adb
    Ensure-Docker
}

# ---------------------------------------------------------------------------
# Helper processes and ADB
# ---------------------------------------------------------------------------

function Stop-Helpers {
    $procs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Name -like 'python*' -and
            $_.CommandLine -match 'eth_server\.py|pass_front\.py'
        })

    foreach ($proc in $procs) {
        Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue
    }
    Remove-Item $HelperPidFile -ErrorAction SilentlyContinue
}

function Start-Helpers {
    param([string]$TlsCert = '')

    Ensure-Python

    $ethServer = Join-Path $GuideDir 'eth_server.py'
    if (-not (Test-Path $ethServer)) {
        Stop-WithError "Missing $ethServer. Is the repo complete?"
    }

    $log = Join-Path $GuideDir 'eth_server.log'
    $errLog = Join-Path $GuideDir 'eth_server.err.log'
    Set-Content -Path $log -Value $null
    Set-Content -Path $errLog -Value $null
    Set-Content -Path (Join-Path $TlsDir 'pass_front.log') -Value $null

    $arguments = @()
    if ($script:PyPre) { $arguments += $script:PyPre }
    # Force UTF-8 so the check-mark banner does not crash on a cp1252 pipe.
    $arguments += @('-X', 'utf8', '-u', ('"' + $ethServer + '"'))

    # eth_server.py launches pass_front.py with an inherited environment, so
    # TLS_CERT here selects the certificate chain (e.g. the forged JHS chain).
    if ($TlsCert) { $env:TLS_CERT = $TlsCert }
    try {
        $proc = Start-Process -FilePath $script:PyExe -ArgumentList $arguments `
            -WorkingDirectory $GuideDir -RedirectStandardOutput $log -RedirectStandardError $errLog `
            -WindowStyle Hidden -PassThru
    }
    finally {
        if ($TlsCert) { Remove-Item Env:TLS_CERT -ErrorAction SilentlyContinue }
    }

    Set-Content -Path $HelperPidFile -Value $proc.Id
    Start-Sleep -Seconds 3
    return $log
}

function Get-AdbDeviceState([string]$Address) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = @(& $script:Adb devices 2>$null)
    }
    finally {
        $ErrorActionPreference = $previous
    }
    foreach ($line in $lines) {
        if ($line -match '^(\S+)\s+(\S+)') {
            if ($matches[1] -eq $Address) { return $matches[2] }
        }
    }
    return 'unknown'
}

function Get-AdbState([string]$Address) {
    # PS 5.1 turns native stderr into a terminating error when
    # $ErrorActionPreference is Stop; adb prints "no such device" on a first
    # disconnect and "failed to authenticate" while the TV dialog is pending.
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $script:Adb disconnect $Address 2>$null | Out-Null
        & $script:Adb connect $Address 2>$null | Out-Null
        Start-Sleep -Milliseconds 800
    }
    finally {
        $ErrorActionPreference = $previous
    }
    return (Get-AdbDeviceState $Address)
}

# Address for clean/restore: -Target wins, else the box on the direct cable.
function Get-BoxAddress {
    if ($Target) { return $Target }
    return "${StbIp}:5555"
}

function Connect-Adb([string]$Address, [switch]$Prompt) {
    $state = Get-AdbState $Address

    if ($state -ne 'device' -and $Prompt) {
        Write-Host ''
        Write-Host "  Look at the TV: 'Allow USB debugging?'" -ForegroundColor Yellow
        Write-Host "  Tick 'Always allow' and press Allow with the remote." -ForegroundColor Yellow
        Write-Host ''
        for ($i = 0; $i -lt 60; $i++) {
            Start-Sleep -Seconds 2
            # Hold the TCP connection open while 'unauthorized'; disconnecting
            # every 2 s can dismiss the TV dialog on some firmwares (e.g. 22.1.09).
            $state = Get-AdbDeviceState $Address
            if ($state -eq 'device') { break }
            if ($state -eq 'offline' -or $state -eq 'unknown') {
                $state = Get-AdbState $Address
                if ($state -eq 'device') { break }
            }
        }
    }

    if ($state -ne 'device') {
        Stop-WithError "ADB state is '$state'. Wake the TV, accept the dialog, then run: adb kill-server; adb connect $Address"
    }

    return $state
}

# Make Developer Options and ADB survive reboots without the local ACS. The
# firmware resets adb_enabled on a clean boot unless both settings are stored
# explicitly; persist.adb.tcp.port is rejected, so use Android Settings.
function Enable-PersistentAdb([string]$Address) {
    $failed = @()
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        foreach ($key in @('development_settings_enabled', 'adb_enabled')) {
            & $script:Adb -s $Address shell "settings put global $key 1" 2>$null | Out-Null
            $value = ((& $script:Adb -s $Address shell "settings get global $key" 2>$null) -join '').Trim()
            if ($value -ne '1') { $failed += $key }
        }
    }
    finally {
        $ErrorActionPreference = $previous
    }
    if ($failed.Count -gt 0) {
        Stop-WithError "Could not set persistent ADB ($($failed -join ', ')). ADB may not survive a reboot."
    }
    Write-Ok 'Developer Options + ADB enabled and set to survive reboots'
}

# ---------------------------------------------------------------------------
# GenieACS tasks
# ---------------------------------------------------------------------------
# The queue logic lives in scripts/acs.py (shared with the Unix scripts).

# ---------------------------------------------------------------------------
# Agent-facing state
# ---------------------------------------------------------------------------

$UnlockMarker = Join-Path $StateDir 'unlock-queued'

function Set-UnlockQueued {
    New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
    (Get-Date).ToUniversalTime().ToString('o') | Set-Content -Path $UnlockMarker -Encoding ascii
}

function Clear-UnlockQueued {
    Remove-Item -Path $UnlockMarker -Force -ErrorAction SilentlyContinue
}

# A queued task only runs at the next boot. Remember it so `next` asks the
# agent to wait, not to queue a second task. Stale markers (over an hour) are
# ignored so a failed attempt cannot wedge the loop.
function Test-UnlockQueued {
    if (-not (Test-Path $UnlockMarker)) { return $false }
    $raw = Get-Content $UnlockMarker -ErrorAction SilentlyContinue | Select-Object -First 1
    $when = [datetime]::MinValue
    if (-not [datetime]::TryParse([string]$raw, [ref]$when)) {
        Clear-UnlockQueued
        return $false
    }
    if (((Get-Date).ToUniversalTime() - $when.ToUniversalTime()).TotalMinutes -gt 60) {
        Clear-UnlockQueued
        return $false
    }
    return $true
}

function Show-Next {
    if (-not $script:Adb) { $script:Adb = Resolve-Adb }

    $adapter = Find-WiredAdapter $InterfaceAlias
    $alias = ''
    if ($adapter) { $alias = $adapter.Name }

    if ($alias -and (Test-LabAddress $alias)) { $lab = 'present' } else { $lab = 'missing' }

    $fwCount = 0
    if ($alias) {
        $fwCount = @(Get-NetFirewallRule -DisplayName "$FirewallName*" -ErrorAction SilentlyContinue).Count
    }
    if ($fwCount -gt 0) { $fw = 'present' } else { $fw = 'missing' }

    $script:Docker = Get-DockerExe
    if (-not $script:Docker) {
        $docker = 'missing'
    }
    elseif (-not (Test-DockerReady)) {
        $docker = 'stopped'
    }
    elseif (-not (Test-DockerLinux)) {
        $docker = 'windows-containers'
    }
    else {
        $docker = 'ready'
    }

    if (Test-TcpPort '127.0.0.1' 7557) { $nbi = 'up' } else { $nbi = 'down' }
    if (Test-TcpPort '127.0.0.1' 8443) { $tls = 'up' } else { $tls = 'down' }
    if (@(Get-NetUDPEndpoint -LocalPort 67 -ErrorAction SilentlyContinue).Count -gt 0) { $dhcp = 'up' } else { $dhcp = 'down' }

    if (Test-Connection -ComputerName $StbIp -Count 1 -Quiet -ErrorAction SilentlyContinue) { $box = 'yes' } else { $box = 'no' }
    if (Test-TcpPort $StbIp 5555) { $adbPort = 'open' } else { $adbPort = 'closed' }

    $target = "${StbIp}:5555"
    $devState = 'no'
    if ($script:Adb) {
        # PS 5.1 treats adb's cold-start stderr banner as a terminating error
        # under $ErrorActionPreference = 'Stop'.
        $previous = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $adbRows = @(& $script:Adb devices 2>$null)
        }
        finally {
            $ErrorActionPreference = $previous
        }
        foreach ($row in $adbRows) {
            $fields = $row -split '\s+'
            if ($fields.Count -ge 2 -and $fields[0] -eq $target) { $devState = $fields[1]; break }
        }
    }

    # ADB is already attached, so any unlock marker left from an earlier
    # attempt is stale.
    if ($devState -eq 'device') {
        if (Test-UnlockQueued) { Clear-UnlockQueued }
        $queued = 'no'
    }
    elseif (Test-UnlockQueued) { $queued = 'yes' } else { $queued = 'no' }

    $model = 'unknown'
    $clean = 'no'
    if ($devState -eq 'device') {
        $previous = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $m = ((& $script:Adb -s $target shell getprop ro.product.model 2>$null) -join '').Trim()
            if ($m) { $model = $m }
            & $script:Adb -s $target shell pm path com.gathin.tvhome 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $homeActivity = ((& $script:Adb -s $target shell 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME' 2>$null) -join "`n").Trim()
                if ($homeActivity -match 'com\.gathin\.tvhome') { $clean = 'yes' }
            }
        }
        finally {
            $ErrorActionPreference = $previous
        }
    }

    $nextAction = ''
    $nextCommand = ''
    $nextInstruction = ''

    if (-not $alias) {
        $nextAction = 'adapter'
        $nextInstruction = "Plug an Ethernet cable or USB adapter into the PC, then plug the other end into the box's LAN port."
    }
    elseif ($docker -eq 'windows-containers') {
        $nextAction = 'switch_containers'
        $nextInstruction = 'Docker Desktop is set to Windows containers. Right-click its tray icon and choose "Switch to Linux containers".'
    }
    elseif ($docker -eq 'missing' -or $docker -eq 'stopped' -or -not $script:Adb) {
        $nextAction = 'setup'
        $nextCommand = "& $SelfPath setup"
        $nextInstruction = 'Install the missing tools and prepare the direct cable (asks for admin).'
    }
    elseif ($lab -eq 'missing' -or $fw -eq 'missing') {
        $nextAction = 'setup'
        $nextCommand = "& $SelfPath setup"
        $nextInstruction = 'Prepare the PC: firewall and 192.168.10.1 on the Ethernet port (asks for admin).'
    }
    elseif ($nbi -ne 'up') {
        $nextAction = 'start'
        $nextCommand = "& $SelfPath start"
        $nextInstruction = 'Start the local ACS server.'
    }
    elseif ($box -ne 'yes') {
        $nextAction = 'power_cycle'
        $nextInstruction = "Make sure the cable is in the box's LAN port, then unplug the box's power, wait 5 seconds, and plug it back in."
    }
    elseif ($adbPort -ne 'open' -and $queued -eq 'yes') {
        $nextAction = 'unlock_wait'
        $nextCommand = "& $SelfPath unlock -WaitOnly"
        $nextInstruction = 'The ADB task is queued. Cold-boot the box now: unplug its power, wait 5 seconds, plug it back in. Then run the wait step.'
    }
    elseif ($adbPort -ne 'open') {
        $nextAction = 'unlock'
        $nextCommand = "& $SelfPath unlock -QueueOnly"
        $nextInstruction = 'Queue the ADB task, then reboot the box when asked.'
    }
    elseif ($devState -eq 'unauthorized') {
        $nextAction = 'accept_adb'
        $nextInstruction = "On the TV, tick 'Always allow' and press Allow with the remote."
    }
    elseif ($devState -ne 'device') {
        # Port is open but this PC has no transport; connecting is what makes
        # the TV dialog appear.
        $nextAction = 'connect'
        $nextCommand = "& $SelfPath unlock -WaitOnly"
        $nextInstruction = "ADB is open on the box but this PC is not attached. Run the connect step; if the TV asks, tick 'Always allow' and press Allow."
    }
    elseif ($clean -ne 'yes') {
        $nextAction = 'clean'
        $nextCommand = "& $SelfPath clean"
        $nextInstruction = 'Back up the box, install CleanYourTV v3.6.0, uninstall Jio/OTT packages, set stock Settings, AdGuard DNS and sleep-off, install optional apps, reboot and verify.'
    }
    else {
        $nextAction = 'done'
        $nextInstruction = 'The box is cleaned. Run verify if needed, then cleanup and move the cable back to the router.'
    }

    Write-Host 'PLATFORM=windows'
    Write-Host "IFACE=$alias"
    Write-Host "LAB_ADDRESS=$lab"
    Write-Host "FIREWALL=$fw"
    Write-Host "DOCKER=$docker"
    Write-Host "NBI=$nbi"
    Write-Host "TLS=$tls"
    Write-Host "DHCP=$dhcp"
    Write-Host "BOX_REACHABLE=$box"
    Write-Host "ADB_PORT=$adbPort"
    Write-Host "ADB_DEVICE=$devState"
    Write-Host "UNLOCK_QUEUED=$queued"
    Write-Host "MODEL=$model"
    Write-Host "CLEAN_HOME=$clean"
    Write-Host "NEXT_ACTION=$nextAction"
    Write-Host "NEXT_COMMAND=$nextCommand"
    Write-Host "NEXT_INSTRUCTION=$nextInstruction"
}

# ---------------------------------------------------------------------------
# Per-unit backup, rollback, optional apps and verification
# ---------------------------------------------------------------------------

function Get-BoxPackagesByRole([string]$Group, [string]$Role) {
    if (-not (Test-Path $PackagesFile)) { return @() }
    foreach ($line in Get-Content -Path $PackagesFile) {
        $fields = $line.Trim() -split '\s+'
        if ($fields.Count -ge 3 -and $fields[0] -eq $Group -and $fields[2] -eq $Role) {
            $fields[1]
        }
    }
}

function Invoke-BoxShell {
    param([string]$Address, [string]$Command)
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = @(& $script:Adb -s $Address shell $Command 2>$null)
    }
    finally {
        $ErrorActionPreference = $previous
    }
    return @($lines | ForEach-Object { ([string]$_).TrimEnd("`r") })
}

function Get-BoxSetting([string]$Address, [string]$Namespace, [string]$Key) {
    $out = Invoke-BoxShell $Address "settings get $Namespace $Key"
    $value = (@($out) | Select-Object -Last 1)
    if ($null -eq $value) { return 'null' }
    return ([string]$value).Trim()
}

function Set-CleanHomeAccessibility([string]$Address) {
    $current = Get-BoxSetting $Address 'secure' 'enabled_accessibility_services'
    $kept = @()
    foreach ($entry in @(([string]$current) -split ':')) {
        if ([string]::IsNullOrWhiteSpace($entry) -or $entry -eq 'null') { continue }
        if ($entry -match '^com\.gathin\.tvhome/(?:\.HomeKeyService|\.InputKeyService|com\.gathin\.tvhome\.HomeKeyService|com\.gathin\.tvhome\.InputKeyService)$') { continue }
        $kept += $entry
    }
    $kept += @('com.gathin.tvhome/.HomeKeyService', 'com.gathin.tvhome/.InputKeyService')
    Invoke-BoxShell $Address ("settings put secure enabled_accessibility_services '" + ($kept -join ':') + "'") | Out-Null
}

function Set-BoxSetting([string]$Address, [string]$Namespace, [string]$Key, [string]$Value) {
    Invoke-BoxShell $Address "settings put $Namespace $Key $Value" | Out-Null
}

function Get-BoxUnitKey([string]$Address) {
    $model = ((Invoke-BoxShell $Address 'getprop ro.product.model') -join '').Trim()
    $build = ((Invoke-BoxShell $Address 'getprop ro.build.display.id') -join '').Trim()
    $raw = if ($Unit) { $Unit } else { "$model-$build" }
    $key = ($raw -replace '[^A-Za-z0-9._-]', '_').Trim('_')
    if (-not $key) { $key = 'unit' }
    return [pscustomobject]@{ Key = $key; Model = $model; Build = $build }
}

function Get-BoxBackupDir([string]$Address) {
    $unit = Get-BoxUnitKey $Address
    return [pscustomobject]@{
        Key  = $unit.Key
        Model = $unit.Model
        Build = $unit.Build
        Path = (Join-Path $BackupRoot $unit.Key)
    }
}

# JHS-series (JioOS 2.0) boxes re-open ADB :5555 on every cold boot from the
# TR-069 client marked with the jhs_keep role (persist.iwedia.tr.adb.state).
# Never remove it there.
function Test-JhsBox([string]$Address) {
    $model = ((Invoke-BoxShell $Address 'getprop ro.product.model') -join '').Trim()
    $build = ((Invoke-BoxShell $Address 'getprop ro.build.display.id') -join '').Trim()
    return ("$model $build" -match '(?i)jhs|jhcs')
}

function Test-JhsProtectedPackage([string]$Package) {
    $protected = @(Get-BoxPackagesByRole 'core' 'jhs_keep') | Select-Object -First 1
    return ([bool]$protected -and $Package -eq $protected)
}

function Get-LatestBackupDir {
    if (-not (Test-Path $BackupRoot)) { return $null }
    $dirs = @(Get-ChildItem -Path $BackupRoot -Directory -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending)
    if ($dirs.Count -eq 0) { return $null }
    return $dirs[0].FullName
}

function Pull-RemoteFile([string]$Address, [string]$Remote, [string]$Local) {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if (Test-Path $Local) { Remove-Item -LiteralPath $Local -Force -ErrorAction SilentlyContinue }
        & $script:Adb -s $Address pull $Remote $Local 2>$null | Out-Null
        $ok = ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $Local) -and ((Get-Item -LiteralPath $Local).Length -gt 0))
    }
    finally {
        $ErrorActionPreference = $previous
    }
    if (-not $ok -and (Test-Path -LiteralPath $Local)) {
        Remove-Item -LiteralPath $Local -Force -ErrorAction SilentlyContinue
    }
    return $ok
}

function New-RollbackScript([string]$BackupDir, [string]$UnitName) {
    $managed = @()
    foreach ($group in @('core', 'ott', 'disable')) {
        $managed += @(Get-BoxPackages $group)
    }
    $managed = @($managed | Where-Object { $_ } | Sort-Object -Unique)
    $managedLiteral = ($managed | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ', '
    $stockLauncher = @(Get-BoxPackagesByRole 'core' 'stock_launcher') | Select-Object -First 1
    if (-not $stockLauncher) { $stockLauncher = '' }
    $stockSettings = @(Get-BoxPackagesByRole 'disable' 'stock_settings') | Select-Object -First 1
    if (-not $stockSettings) { $stockSettings = '' }

    $templatePath = Join-Path $RepoRoot 'scripts\rollback.ps1.template'
    if (-not (Test-Path -LiteralPath $templatePath)) {
        Stop-WithError "Rollback template missing at: $templatePath"
    }
    $template = Get-Content -LiteralPath $templatePath -Raw
    $content = $template.Replace('__MANAGED_PS__', $managedLiteral).
        Replace('__STOCK_LAUNCHER__', $stockLauncher).
        Replace('__STOCK_SETTINGS__', $stockSettings).
        Replace('__UNIT__', $UnitName)
    Set-Content -Path (Join-Path $BackupDir 'rollback.ps1') -Value $content -Encoding ASCII
}
function Backup-BoxState([string]$Address) {
    $info = Get-BoxBackupDir $Address
    $dir = $info.Path
    $rollback = Join-Path $dir 'rollback.ps1'

    if ((Test-Path -LiteralPath $rollback) -and -not $ForceBackup) {
        $cleanInstalled = ((Invoke-BoxShell $Address 'pm path com.gathin.tvhome') -join "`n") -match 'package:'
        if ($cleanInstalled) {
            New-RollbackScript $dir $info.Key
            Write-Ok "Using existing backup: .state\backups\$($info.Key)"
            return $dir
        }
        # The box is still stock, so a backup already here belongs to a
        # different unit with the same model/build. Keep that rollback for the
        # old unit and take a fresh backup for this one.
        $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
        $archive = Join-Path $BackupRoot "$($info.Key)-$stamp"
        $suffix = 1
        while (Test-Path -LiteralPath $archive) {
            $archive = Join-Path $BackupRoot "$($info.Key)-$stamp-$suffix"
            $suffix++
        }
        try {
            Move-Item -LiteralPath $dir -Destination $archive -ErrorAction Stop
            Write-Note "Archived previous backup: .state\backups\$(Split-Path -Leaf $archive)"
        }
        catch {
            Stop-WithError "Could not archive the existing backup at .state\backups\$($info.Key). Move it aside or re-run with -ForceBackup."
        }
    }
    if (Test-Path -LiteralPath $dir) {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
    foreach ($sub in @('', 'launcher', 'tvhome', 'screenshots')) {
        $path = if ($sub) { Join-Path $dir $sub } else { $dir }
        New-Item -ItemType Directory -Force -Path $path | Out-Null
    }

    [pscustomobject]@{
        unit        = $info.Key
        model       = $info.Model
        build       = $info.Build
        created_utc = (Get-Date).ToUniversalTime().ToString('o')
    } | ConvertTo-Json | Set-Content -Path (Join-Path $dir 'meta.json') -Encoding UTF8

    $homeComponent = ''
    $stockLauncherPkg = @(Get-BoxPackagesByRole 'core' 'stock_launcher') | Select-Object -First 1
    if ($stockLauncherPkg) {
        $homeComponent = ((Invoke-BoxShell $Address "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME $stockLauncherPkg") -join "`n").Trim()
    }
    if ($homeComponent -notmatch '/') {
        $homeComponent = ((Invoke-BoxShell $Address 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME') -join "`n").Trim()
    }
    if ($homeComponent -match '/' -and $homeComponent -notmatch '^com\.gathin\.tvhome/') {
        Set-Content -Path (Join-Path $dir 'stock_home_component.txt') -Value $homeComponent -Encoding ASCII
    }

    # Existing launcher APK(s): the stock launcher and any installed CleanYourTV.
    $launcherPackages = @(Get-BoxPackagesByRole 'core' 'stock_launcher')
    $launcherPackages += 'com.gathin.tvhome'
    $launcherManifest = Join-Path $dir 'launcher_manifest.txt'
    $launcherCount = 0
    foreach ($package in $launcherPackages) {
        $paths = @(Invoke-BoxShell $Address "pm path $package" |
            Where-Object { $_ -match '^package:' } |
            ForEach-Object { $_.Substring(8).Trim() })
        $index = 0
        foreach ($remote in $paths) {
            $base = ($remote -replace '^.*/', '')
            $safe = ("$package-$index-$base" -replace '[^A-Za-z0-9._-]', '_')
            $local = Join-Path (Join-Path $dir 'launcher') $safe
            if (Pull-RemoteFile $Address $remote $local) {
                Add-Content -Path $launcherManifest -Value "$package|launcher/$safe" -Encoding ASCII
                $launcherCount++
            }
            $index++
        }
    }

    $disabled = @(Invoke-BoxShell $Address 'pm list packages -d' |
        Where-Object { $_ -match '^package:' } |
        ForEach-Object { $_.Substring(8).Trim() } |
        Where-Object { $_ } |
        Sort-Object -Unique)
    Set-Content -Path (Join-Path $dir 'disabled_packages.txt') -Value ($disabled -join "`n") -Encoding ASCII

    $packagesBefore = @(Invoke-BoxShell $Address 'pm list packages' |
        Where-Object { $_ -match '^package:' } |
        ForEach-Object { $_.Substring(8).Trim() } |
        Where-Object { $_ } |
        Sort-Object -Unique)
    Set-Content -Path (Join-Path $dir 'packages_before.txt') -Value ($packagesBefore -join "`n") -Encoding ASCII

    # Existing CleanYourTV config.json and wallpapers (through ThemeProvider, with file fallback).
    if ($packagesBefore -contains 'com.gathin.tvhome') {
        $tvDir = Join-Path $dir 'tvhome'
        $tmp = '/data/local/tmp/jio-tvhome-backup'
        $cfgLocal = Join-Path $tvDir 'config.json'
        Invoke-BoxShell $Address "content read --uri content://com.gathin.tvhome.theme/config.json > $tmp-config.json 2>/dev/null" | Out-Null
        $gotConfig = Pull-RemoteFile $Address "$tmp-config.json" $cfgLocal
        if (-not $gotConfig) {
            $gotConfig = Pull-RemoteFile $Address '/sdcard/Android/data/com.gathin.tvhome/files/config.json' $cfgLocal
        }
        if ($gotConfig) {
            try { Get-Content -LiteralPath $cfgLocal -Raw | ConvertFrom-Json | Out-Null }
            catch { Remove-Item -LiteralPath $cfgLocal -Force -ErrorAction SilentlyContinue }
        }

        $wpLocal = Join-Path $tvDir 'wallpaper.jpg'
        Invoke-BoxShell $Address "content read --uri content://com.gathin.tvhome.theme/wallpaper.jpg > $tmp-wallpaper.jpg 2>/dev/null" | Out-Null
        if (-not (Pull-RemoteFile $Address "$tmp-wallpaper.jpg" $wpLocal)) {
            [void](Pull-RemoteFile $Address '/sdcard/Android/data/com.gathin.tvhome/files/wallpaper.jpg' $wpLocal)
        }

        $wallpaperNames = @(Invoke-BoxShell $Address "ls -1 /sdcard/Android/data/com.gathin.tvhome/files/wallpapers 2>/dev/null" |
            Where-Object { $_ -match '\.(jpg|jpeg|png|webp)$' -or $_ -eq 'captions.txt' })
        if ($wallpaperNames.Count -gt 0) {
            $wallpaperDir = Join-Path $tvDir 'wallpapers'
            New-Item -ItemType Directory -Force -Path $wallpaperDir | Out-Null
            foreach ($name in $wallpaperNames) {
                $local = Join-Path $wallpaperDir $name
                Invoke-BoxShell $Address "content read --uri content://com.gathin.tvhome.theme/wallpapers/$name > $tmp-$name 2>/dev/null" | Out-Null
                if (-not (Pull-RemoteFile $Address "$tmp-$name" $local)) {
                    [void](Pull-RemoteFile $Address "/sdcard/Android/data/com.gathin.tvhome/files/wallpapers/$name" $local)
                }
            }
        }
        Invoke-BoxShell $Address "rm -f $tmp-* 2>/dev/null" | Out-Null
    }

    $settingKeys = @(
        @('global', 'ota_disable_automatic_update'),
        @('global', 'adb_enabled'),
        @('global', 'development_settings_enabled'),
        @('global', 'private_dns_mode'),
        @('global', 'private_dns_specifier'),
        @('global', 'stay_on_while_plugged_in'),
        @('global', 'auto_time'),
        @('global', 'auto_time_zone'),
        @('secure', 'enabled_accessibility_services'),
        @('secure', 'accessibility_enabled'),
        @('secure', 'enabled_notification_listeners'),
        @('secure', 'screensaver_components'),
        @('secure', 'screensaver_enabled'),
        @('secure', 'screensaver_activate_on_sleep'),
        @('secure', 'sleep_timeout'),
        @('secure', 'user_setup_complete'),
        @('secure', 'tv_user_setup_complete'),
        @('system', 'screen_off_timeout')
    )
    $settingLines = foreach ($item in $settingKeys) {
        $value = Get-BoxSetting $Address $item[0] $item[1]
        "$($item[0])|$($item[1])|$value"
    }
    Set-Content -Path (Join-Path $dir 'settings_before.txt') -Value ($settingLines -join "`n") -Encoding UTF8

    Set-Content -Path (Join-Path $dir 'added_packages.txt') -Value '' -Encoding ASCII
    New-RollbackScript -BackupDir $dir -UnitName $info.Key

    Write-Ok "Backed up launcher APKs ($launcherCount), disabled packages ($($disabled.Count)) and settings to .state\backups\$($info.Key)"
    return $dir
}

function Get-OptionalApps {
    if (-not (Test-Path $AppsFile)) { return @() }
    $apps = @()
    foreach ($raw in Get-Content -Path $AppsFile) {
        $line = ($raw -split '#', 2)[0].Trim()
        if (-not $line) { continue }
        $fields = @($line -split '\|' | ForEach-Object { $_.Trim() })
        if ($fields.Count -lt 3 -or -not $fields[0] -or -not $fields[1]) { continue }
        $grants = @()
        if ($fields.Count -ge 4 -and $fields[3]) {
            $grants = @($fields[3] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
        $appOps = @()
        if ($fields.Count -ge 5 -and $fields[4]) {
            $appOps = @($fields[4] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        }
        $apps += [pscustomobject]@{
            Apk      = $fields[0]
            Package  = $fields[1]
            Version  = $fields[2]
            Grants   = $grants
            AppOps   = $appOps
        }
    }
    return $apps
}

function Install-OptionalApps([string]$Address, [string]$BackupDir) {
    $apps = @(Get-OptionalApps)
    if ($apps.Count -eq 0) { return }

    $appsRoot = $AppsDir
    if (-not $appsRoot) { $appsRoot = $env:APPS_DIR }
    if (-not $appsRoot) { $appsRoot = Join-Path $RepoRoot 'vendor\apps' }
    if (-not [System.IO.Path]::IsPathRooted($appsRoot)) {
        $appsRoot = Join-Path $RepoRoot $appsRoot
    }

    $before = @()
    $beforeFile = Join-Path $BackupDir 'packages_before.txt'
    if (Test-Path $beforeFile) {
        $before = @(Get-Content $beforeFile | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    $addedFile = Join-Path $BackupDir 'added_packages.txt'
    if (-not (Test-Path $addedFile)) { Set-Content -Path $addedFile -Value '' -Encoding ASCII }

    $installedCount = 0
    $skippedCount = 0
    foreach ($app in $apps) {
        $apkPath = Join-Path $appsRoot $app.Apk
        if (-not (Test-Path -LiteralPath $apkPath)) {
            Write-Note "Optional app skipped (APK not found): $($app.Apk)"
            $skippedCount++
            continue
        }

        Write-Step "Installing optional app $($app.Apk)"
        $previous = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $output = @(& $script:Adb -s $Address install -r $apkPath 2>&1)
            $code = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $previous
        }
        $text = ($output | Out-String)
        if ($code -ne 0 -or $text -notmatch 'Success') {
            Write-Note "Could not install $($app.Apk): $(($output | Select-Object -Last 1) -join ' ')"
            continue
        }

        $dump = (Invoke-BoxShell $Address "dumpsys package $($app.Package)") -join "`n"
        if ($dump -match 'versionName=([^\s]+)') {
            $actual = $matches[1].Trim()
            if ($actual -ne $app.Version) {
                Write-Note "$($app.Package) version is $actual (expected $($app.Version))"
            }
        }
        foreach ($permission in $app.Grants) {
            Invoke-BoxShell $Address "pm grant $($app.Package) $permission" | Out-Null
        }
        foreach ($opSpec in $app.AppOps) {
            if ($opSpec -match '^([^=]+)=(.+)$') {
                $op = $matches[1].Trim()
                $mode = $matches[2].Trim()
            }
            else {
                $op = $opSpec.Trim()
                $mode = 'allow'
            }
            if ($op) {
                Invoke-BoxShell $Address "appops set $($app.Package) $op $mode" | Out-Null
            }
        }
        if ($app.AppOps.Count -gt 0) {
            Invoke-BoxShell $Address 'appops write-settings' | Out-Null
        }

        if ($before -notcontains $app.Package) {
            Add-Content -Path $addedFile -Value $app.Package -Encoding ASCII
        }
        Write-Ok "Installed $($app.Apk) ($($app.Package) $($app.Version))"
        $installedCount++
    }
    if ($installedCount -gt 0) {
        Write-Note 'Jio Installer may show a one-time ALLOW prompt on the TV when it installs an APK.'
    }
    if ($skippedCount -gt 0) {
        Write-Note "$skippedCount optional APK(s) not present in $appsRoot (see apps.txt)."
    }
}

function Restart-BoxAndWait([string]$Address, [int]$TimeoutSeconds = 240) {
    Write-Step 'Rebooting the box once'
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $script:Adb -s $Address reboot 2>$null | Out-Null
    }
    finally {
        $ErrorActionPreference = $previous
    }
    Start-Sleep -Seconds 6
    for ($i = 0; $i -lt $TimeoutSeconds; $i += 3) {
        $state = Get-AdbState $Address
        if ($state -eq 'device') {
            $boot = ((Invoke-BoxShell $Address 'getprop sys.boot_completed') -join '').Trim()
            if ($boot -eq '1') {
                Start-Sleep -Seconds 3
                return $true
            }
        }
        Start-Sleep -Seconds 3
    }
    return $false
}

function Save-BoxScreenshot([string]$Address, [string]$LocalPath) {
    $remote = '/sdcard/jio-stb-verify.png'
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $script:Adb -s $Address shell "screencap -p $remote" 2>$null | Out-Null
        if (Test-Path -LiteralPath $LocalPath) { Remove-Item -LiteralPath $LocalPath -Force -ErrorAction SilentlyContinue }
        & $script:Adb -s $Address pull $remote $LocalPath 2>$null | Out-Null
        & $script:Adb -s $Address shell "rm -f $remote" 2>$null | Out-Null
        return ((Test-Path -LiteralPath $LocalPath) -and ((Get-Item -LiteralPath $LocalPath).Length -gt 0))
    }
    finally {
        $ErrorActionPreference = $previous
    }
}

function Invoke-BoxVerification([string]$Address) {
    $info = Get-BoxBackupDir $Address
    $dir = $info.Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $shotDir = Join-Path $dir 'screenshots'
    New-Item -ItemType Directory -Force -Path $shotDir | Out-Null

    $pass = 0; $warn = 0; $fail = 0
    $report = New-Object System.Collections.Generic.List[string]
    $report.Add("Jio STB verification - $((Get-Date).ToUniversalTime().ToString('o'))")
    $report.Add("model=$($info.Model) build=$($info.Build) unit=$($info.Key)")

    function Add-Result([string]$Name, [bool]$Ok, [string]$Detail, [switch]$WarnOnly) {
        if ($Ok) { $script:verifyPass++; $status = 'PASS' }
        elseif ($WarnOnly) { $script:verifyWarn++; $status = 'WARN' }
        else { $script:verifyFail++; $status = 'FAIL' }
        $line = "$status $Name=$Detail"
        $report.Add($line)
        if ($status -eq 'PASS') { Write-Host "  PASS  $Name" -ForegroundColor Green }
        elseif ($status -eq 'WARN') { Write-Host "  WARN  $Name ($Detail)" -ForegroundColor Yellow }
        else { Write-Host "  FAIL  $Name ($Detail)" -ForegroundColor Red }
    }
    $script:verifyPass = 0; $script:verifyWarn = 0; $script:verifyFail = 0

    $boot = ((Invoke-BoxShell $Address 'getprop sys.boot_completed') -join '').Trim()
    Add-Result 'BOOT_COMPLETED' ($boot -eq '1') $boot

    $homeActivity = ((Invoke-BoxShell $Address 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME') | Select-Object -Last 1)
    if ($null -eq $homeActivity) { $homeActivity = '' }
    $homeActivity = ([string]$homeActivity).Trim()
    Add-Result 'HOME' ($homeActivity -match '^com\.gathin\.tvhome/') $homeActivity

    $a11y = Get-BoxSetting $Address 'secure' 'enabled_accessibility_services'
    $a11yOn = Get-BoxSetting $Address 'secure' 'accessibility_enabled'
    # Android may store either the short (pkg/.Service) or expanded
    # (pkg/pkg.Service) component form, and JHS keeps extra vendor services.
    $hasHomeKey = ($a11y -match 'com\.gathin\.tvhome/(?:\.HomeKeyService|com\.gathin\.tvhome\.HomeKeyService)')
    $hasInputKey = ($a11y -match 'com\.gathin\.tvhome/(?:\.InputKeyService|com\.gathin\.tvhome\.InputKeyService)')
    Add-Result 'HOME_KEY_SERVICE' $hasHomeKey $a11y
    Add-Result 'INPUT_KEY_SERVICE' $hasInputKey $a11y
    Add-Result 'ACCESSIBILITY_ENABLED' ($a11yOn -eq '1') $a11yOn

    $listeners = Get-BoxSetting $Address 'secure' 'enabled_notification_listeners'
    # Android stores the flattened component (pkg/pkg.Class); accept both forms.
    Add-Result 'GUARD_REVIVAL' ($listeners -match 'com\.gathin\.tvhome/(?:\.|com\.gathin\.tvhome\.)GuardRevival') $listeners

    $dumpA11y = (Invoke-BoxShell $Address 'dumpsys accessibility') -join "`n"
    $crashedOk = $true
    if ($dumpA11y -match 'Crashed services:\s*\[([^\]]*)\]') {
        $crashedOk = ($matches[1].Trim() -eq '')
    }
    Add-Result 'CRASHED_SERVICES' $crashedOk $(if ($crashedOk) { '[]' } else { 'non-empty (see dumpsys accessibility)' })

    $dump = (Invoke-BoxShell $Address 'dumpsys package com.gathin.tvhome') -join "`n"
    $fineLoc = ($dump -match 'ACCESS_FINE_LOCATION: granted=true')
    $writeSecure = ($dump -match 'WRITE_SECURE_SETTINGS: granted=true')
    Add-Result 'LOCATION_PERMISSION' $fineLoc $(if ($fineLoc) { 'granted' } else { 'missing' })
    Add-Result 'WRITE_SECURE_SETTINGS' $writeSecure $(if ($writeSecure) { 'granted' } else { 'missing' })

    $autoStart = ((Invoke-BoxShell $Address 'appops get com.gathin.tvhome APP_AUTO_START') -join ' ')
    if ($autoStart -notmatch 'allow') {
        $autoStart = ((Invoke-BoxShell $Address 'appops get com.gathin.tvhome AUTO_START') -join ' ')
    }
    if ($autoStart -notmatch 'allow' -and ([string]::IsNullOrWhiteSpace($autoStart) -or $autoStart -match 'Unknown operation')) {
        # Some Jio firmware builds do not define the auto-start appops at all.
        Add-Result 'AUTO_START' $false 'op not defined on this firmware' -WarnOnly
    }
    else {
        Add-Result 'AUTO_START' ($autoStart -match 'allow') $autoStart
    }

    $configRaw = (Invoke-BoxShell $Address 'content read --uri content://com.gathin.tvhome.theme/config.json') -join "`n"
    $configOk = $false
    $configDetail = 'unreadable'
    try {
        $cfg = $configRaw | ConvertFrom-Json
        $appLib = ($cfg.app_library -eq $true)
        $tileMenu = ($cfg.tile_menu -eq $true)
        $configOk = ($appLib -and $tileMenu)
        $configDetail = "app_library=$($appLib.ToString().ToLower()) tile_menu=$($tileMenu.ToString().ToLower())"
    }
    catch { }
    Add-Result 'TVHOME_CONFIG' $configOk $configDetail

    $stockSettings = @(Get-BoxPackagesByRole 'disable' 'stock_settings') | Select-Object -First 1
    if ($stockSettings) {
        $allPkgs = @(Invoke-BoxShell $Address 'pm list packages' |
            Where-Object { $_ -match '^package:' } |
            ForEach-Object { $_.Substring(8).Trim() })
        if ($allPkgs -notcontains $stockSettings) {
            Add-Result 'STOCK_SETTINGS_DISABLED' $true "$stockSettings (not installed)"
        }
        else {
            $disabledList = (Invoke-BoxShell $Address 'pm list packages -d') -join "`n"
            Add-Result 'STOCK_SETTINGS_DISABLED' ($disabledList -match ("package:" + [regex]::Escape($stockSettings))) $stockSettings
        }
    }
    $settingsResolve = ((Invoke-BoxShell $Address 'cmd package resolve-activity --brief -a android.settings.SETTINGS') | Select-Object -Last 1)
    $wifiResolve = ((Invoke-BoxShell $Address 'cmd package resolve-activity --brief -a android.settings.WIFI_SETTINGS') | Select-Object -Last 1)
    if ($null -eq $settingsResolve) { $settingsResolve = '' }
    if ($null -eq $wifiResolve) { $wifiResolve = '' }
    $settingsResolve = ([string]$settingsResolve).Trim()
    $wifiResolve = ([string]$wifiResolve).Trim()
    if (-not $wifiResolve -or $wifiResolve -match 'No activity found') {
        # Android TV Settings routes Wi-Fi through its Network screen; JHS
        # builds do not register the plain WIFI_SETTINGS intent.
        $wifiResolve = ((Invoke-BoxShell $Address 'cmd package resolve-activity --brief -a android.settings.WIFI_ADD_NETWORKS') | Select-Object -Last 1)
        if ($null -eq $wifiResolve) { $wifiResolve = '' }
        $wifiResolve = ([string]$wifiResolve).Trim()
    }
    Add-Result 'SETTINGS_PILL' ($settingsResolve -match '^com\.android\.tv\.settings/') $settingsResolve
    Add-Result 'WIFI_PILL' ($wifiResolve -match '^com\.android\.tv\.settings/') $wifiResolve

    $wifiDump = (Invoke-BoxShell $Address 'dumpsys wifi') -join "`n"
    $ssidMatch = [regex]::Match($wifiDump, 'SSID:\s*"?([^",\r\n]+)')
    $ssid = if ($ssidMatch.Success) { $ssidMatch.Groups[1].Value.Trim() } else { '' }
    $wifiOk = ($ssid -ne '' -and $ssid -notmatch '<unknown ssid>' -and $ssid -notmatch '^<none>$')
    if ($wifiOk) {
        Add-Result 'WIFI_SSID_VISIBLE' $true 'connected (SSID hidden)'
    }
    else {
        # The box is on the direct lab cable, so Wi-Fi may be enabled but not
        # associated. Report it as a warning instead of failing the whole run.
        $wifiOn = ((Get-BoxSetting $Address 'global' 'wifi_on') -eq '1')
        Add-Result 'WIFI_SSID_VISIBLE' $false $(if ($wifiOn) { 'Wi-Fi enabled, not connected on the lab cable' } else { 'Wi-Fi off / not connected' }) -WarnOnly
    }

    $dateText = ((Invoke-BoxShell $Address 'date') -join ' ').Trim()
    Add-Result 'CLOCK_DATE' ($dateText -ne '') $dateText

    $dnsMode = Get-BoxSetting $Address 'global' 'private_dns_mode'
    $dnsSpec = Get-BoxSetting $Address 'global' 'private_dns_specifier'
    Add-Result 'ADGUARD_DNS_MODE' ($dnsMode -eq 'hostname') $dnsMode
    Add-Result 'ADGUARD_DNS_SPECIFIER' ($dnsSpec -eq 'dns.adguard-dns.com') $dnsSpec

    $dnsPing = (Invoke-BoxShell $Address 'ping -c 1 -W 3 dns.adguard-dns.com') -join "`n"
    $dnsOk = ($dnsPing -match '1 received')
    Add-Result 'DNS_VALIDATION' $dnsOk $(if ($dnsOk) { 'resolved and reachable' } else { 'not reachable on the lab DNS link' }) -WarnOnly
    $adPing = (Invoke-BoxShell $Address 'ping -c 1 -W 3 doubleclick.net') -join "`n"
    $adBlocked = ($adPing -match 'unknown host|No address associated|Name or service not known|Network is unreachable')
    $adDetail = if ($adBlocked -and $dnsOk) { 'test ad host blocked' } elseif ($adBlocked) { 'inconclusive (DNS unreachable on lab link)' } else { 'test ad host resolved' }
    Add-Result 'AD_BLOCKING' ($adBlocked -and $dnsOk) $adDetail -WarnOnly

    Add-Result 'SLEEP_SCREEN_OFF_TIMEOUT' ((Get-BoxSetting $Address 'system' 'screen_off_timeout') -eq '2147483647') (Get-BoxSetting $Address 'system' 'screen_off_timeout')
    Add-Result 'SLEEP_STAY_ON' ((Get-BoxSetting $Address 'global' 'stay_on_while_plugged_in') -eq '7') (Get-BoxSetting $Address 'global' 'stay_on_while_plugged_in')
    Add-Result 'SLEEP_TIMEOUT' ((Get-BoxSetting $Address 'secure' 'sleep_timeout') -eq '-1') (Get-BoxSetting $Address 'secure' 'sleep_timeout')
    Add-Result 'SCREENSAVER_ON_SLEEP_OFF' ((Get-BoxSetting $Address 'secure' 'screensaver_activate_on_sleep') -eq '0') (Get-BoxSetting $Address 'secure' 'screensaver_activate_on_sleep')

    Add-Result 'USER_SETUP_COMPLETE' ((Get-BoxSetting $Address 'secure' 'user_setup_complete') -eq '1') (Get-BoxSetting $Address 'secure' 'user_setup_complete')
    Add-Result 'TV_USER_SETUP_COMPLETE' ((Get-BoxSetting $Address 'secure' 'tv_user_setup_complete') -eq '1') (Get-BoxSetting $Address 'secure' 'tv_user_setup_complete')
    Add-Result 'OTA_FROZEN' ((Get-BoxSetting $Address 'global' 'ota_disable_automatic_update') -eq '1') (Get-BoxSetting $Address 'global' 'ota_disable_automatic_update')
    Add-Result 'ADB_PERSISTENT' ((Get-BoxSetting $Address 'global' 'adb_enabled') -eq '1' -and (Get-BoxSetting $Address 'global' 'development_settings_enabled') -eq '1') 'adb_enabled/development_settings_enabled'

    $before = @()
    $beforeFile = Join-Path $dir 'packages_before.txt'
    if (Test-Path $beforeFile) {
        $before = @(Get-Content $beforeFile | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    $now = @(Invoke-BoxShell $Address 'pm list packages' |
        Where-Object { $_ -match '^package:' } |
        ForEach-Object { $_.Substring(8).Trim() })
    $keep = @(Get-BoxPackages 'keep')
    $keepMissing = @()
    foreach ($pkg in $keep) {
        if ($before -contains $pkg -and $now -notcontains $pkg) { $keepMissing += $pkg }
    }
    Add-Result 'KEEP_SERVICES' ($keepMissing.Count -eq 0) $(if ($keepMissing.Count -eq 0) { "$($keep.Count) preserved" } else { 'missing: ' + ($keepMissing -join ', ') })

    $removed = @()
    $jhs = Test-JhsBox $Address
    foreach ($group in @('core', 'ott')) {
        foreach ($pkg in @(Get-BoxPackages $group)) {
            if ($jhs -and (Test-JhsProtectedPackage $pkg)) { continue }
            if ($before -contains $pkg -and $now -contains $pkg) { $removed += $pkg }
        }
    }
    $removedDetail = if ($removed.Count -eq 0) {
        if ($jhs) { 'all targeted packages removed (JHS keeps the TR-069 client)' } else { 'all targeted packages removed' }
    }
    else { 'still present: ' + ($removed -join ', ') }
    Add-Result 'UNINSTALLED_PACKAGES' ($removed.Count -eq 0) $removedDetail

    $appsRoot = $AppsDir
    if (-not $appsRoot) { $appsRoot = $env:APPS_DIR }
    if (-not $appsRoot) { $appsRoot = Join-Path $RepoRoot 'vendor\apps' }
    if (-not [System.IO.Path]::IsPathRooted($appsRoot)) { $appsRoot = Join-Path $RepoRoot $appsRoot }
    foreach ($app in @(Get-OptionalApps)) {
        $apk = Join-Path $appsRoot $app.Apk
        if (-not (Test-Path -LiteralPath $apk)) { continue }
        $present = ((Invoke-BoxShell $Address "pm path $($app.Package)") -join "`n") -match 'package:'
        Add-Result ("APP_" + ($app.Package -replace '[^A-Za-z0-9]', '_')) $present $(if ($present) { $app.Version } else { 'not installed' })
    }

    $cfgDump = (Invoke-BoxShell $Address 'content read --uri content://com.gathin.tvhome.theme/config.json') -join "`n"
    if ($cfgDump -notmatch 'hidden_apps') {
        $cfgDump = (Invoke-BoxShell $Address 'cat /sdcard/Android/data/com.gathin.tvhome/files/config.json') -join "`n"
    }
    $hiddenOk = ($cfgDump -match '"hidden_apps"') -and ($cfgDump -match '"dock_apps"')
    $jioInstalled = ((Invoke-BoxShell $Address 'pm path io.github.v0idspace.jioinstaller') -join "`n") -match 'package:'
    if ($hiddenOk -and $jioInstalled) {
        $hiddenOk = ($cfgDump -match '"io\.github\.v0idspace\.jioinstaller"')
    }
    Add-Result 'HOME_APPS_FILTERED' $hiddenOk $(if ($hiddenOk) { 'only kept apps pinned; others hidden' } else { 'hidden_apps/dock_apps missing in config.json' }) -WarnOnly

    if ($jioInstalled) {
        $apkHandler = ((Invoke-BoxShell $Address 'cmd package resolve-activity --brief -a android.intent.action.VIEW -d content://com.example/test.apk -t application/vnd.android.package-archive') | Select-Object -Last 1)
        if ($null -eq $apkHandler) { $apkHandler = '' }
        $apkHandler = ([string]$apkHandler).Trim()
        Add-Result 'JIO_INSTALLER_DEFAULT_APK' ($apkHandler -match '^io\.github\.v0idspace\.jioinstaller/') $(if ($apkHandler -match '^io\.github\.v0idspace\.jioinstaller/') { $apkHandler } else { "current: $apkHandler (pick Jio Installer -> Always on first APK)" }) -WarnOnly
    }

    # Screenshots: home, tile menu attempt, settings.
    Invoke-BoxShell $Address 'input keyevent KEYCODE_WAKEUP' | Out-Null
    Invoke-BoxShell $Address 'wm dismiss-keyguard' | Out-Null
    Invoke-BoxShell $Address 'am start -W -a android.intent.action.MAIN -c android.intent.category.HOME' | Out-Null
    Start-Sleep -Seconds 2
    $homeShot = Join-Path $shotDir 'after-reboot-home.png'
    Add-Result 'SCREENSHOT_HOME' (Save-BoxScreenshot $Address $homeShot) 'screenshots/after-reboot-home.png'
    # A real touch hold opens CleanYourTV's tile menu (Replace / Move / Remove /
    # App info). `input keyevent --longpress` only sends a quick click and
    # launches the app instead, so long-press the second tile by coordinates.
    $screenW = 1920
    $screenH = 1080
    $sizeMatch = [regex]::Match(((Invoke-BoxShell $Address 'wm size') -join ' '), '(\d+)x(\d+)')
    if ($sizeMatch.Success) {
        $screenW = [int]$sizeMatch.Groups[1].Value
        $screenH = [int]$sizeMatch.Groups[2].Value
    }
    $tileX = [int][math]::Round($screenW * 0.39)
    $tileY = [int][math]::Round($screenH * 0.77)
    Invoke-BoxShell $Address "input touchscreen swipe $tileX $tileY $tileX $tileY 1400" | Out-Null
    Start-Sleep -Milliseconds 900
    $tileShot = Join-Path $shotDir 'tile-menu.png'
    Add-Result 'SCREENSHOT_TILE_MENU' (Save-BoxScreenshot $Address $tileShot) 'screenshots/tile-menu.png'
    Invoke-BoxShell $Address 'input keyevent KEYCODE_BACK' | Out-Null
    Start-Sleep -Milliseconds 700
    Invoke-BoxShell $Address 'am start -W -a android.settings.SETTINGS' | Out-Null
    Start-Sleep -Seconds 2
    $settingsShot = Join-Path $shotDir 'settings.png'
    Add-Result 'SCREENSHOT_SETTINGS' (Save-BoxScreenshot $Address $settingsShot) 'screenshots/settings.png'
    Invoke-BoxShell $Address 'am start -W -a android.intent.action.MAIN -c android.intent.category.HOME' | Out-Null

    $report.Add("SUMMARY pass=$($script:verifyPass) warn=$($script:verifyWarn) fail=$($script:verifyFail)")
    $reportPath = Join-Path $dir 'verify.txt'
    Set-Content -Path $reportPath -Value ($report -join "`n") -Encoding UTF8
    Write-Host ''
    Write-Ok "Verify: $($script:verifyPass) pass, $($script:verifyWarn) warn, $($script:verifyFail) fail (report: .state\backups\$($info.Key)\verify.txt)"
    return [pscustomobject]@{ Pass = $script:verifyPass; Warn = $script:verifyWarn; Fail = $script:verifyFail; Report = $reportPath }
}

# ---------------------------------------------------------------------------
# Actions
# ---------------------------------------------------------------------------

function Invoke-Setup {
    if (-not (Test-Admin)) {
        Stop-WithError "Run this from an administrator PowerShell window (right-click PowerShell -> Run as administrator)."
    }

    $adapter = Get-WiredAdapter $InterfaceAlias
    $alias = $adapter.Name
    Write-Ok "Ethernet adapter: $alias"

    Ensure-Tools

    Write-Step "Pulling the local ACS images (needs internet)"
    $rc = Invoke-Docker @('compose', '-f', $ComposeFile, 'pull')
    if ($rc -ne 0) {
        Stop-WithError "docker compose pull failed. Connect the laptop to Wi-Fi/internet and re-run."
    }

    Add-FirewallRules $alias
    Set-LabAddress $alias

    Write-Host ''
    Write-Ok 'Laptop is ready.'
    Write-Host '  Next:  .\windows\stb.ps1 start'
}

function Invoke-Start {
    $adapter = Get-WiredAdapter $InterfaceAlias
    $alias = $adapter.Name

    if (-not (Test-LabAddress $alias)) {
        Stop-WithError "'$alias' does not have $LabIp/24 yet. Run: .\windows\stb.ps1 setup"
    }

    Ensure-Docker

    Write-Step 'Starting GenieACS + MongoDB'
    Start-Compose

    Write-Step 'Installing 1-boot USBDebugging preset in GenieACS'
    $presetOk = $false
    for ($p = 0; $p -lt 10; $p++) {
        try {
            $out = Invoke-Acs @('ensure-preset', '--url', $NbiUrl) -Quiet
            if (($out | Out-String) -match 'ready') { $presetOk = $true; break }
        }
        catch { }
        Start-Sleep -Seconds 1
    }
    if ($presetOk) {
        # Restart genieacs so genieacs-cwmp loads the new preset immediately
        # instead of waiting for its cache TTL on Boot #1.
        Invoke-Docker @('restart', 'genieacs') | Out-Null
        Start-Sleep -Seconds 3
        Write-Ok '1-boot USBDebugging preset ready (first cold boot unlocks ADB)'
    }
    else {
        Write-Note 'Could not install 1-boot preset; unlock will queue the task on boot #2 as fallback.'
    }

    $tlsCert = ''
    if ($Jhs) {
        Write-Step 'Preparing the forged eMudhra TLS chain for JHS-series boxes'
        Ensure-Python
        if (-not (Test-Path $StateDir)) { New-Item -ItemType Directory -Force -Path $StateDir | Out-Null }
        $tlsCert = $JhsChainFile

        $cryptoArgs = @()
        if ($script:PyPre) { $cryptoArgs += $script:PyPre }
        $cryptoArgs += @('-c', 'import cryptography')
        & $script:PyExe @cryptoArgs 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Step 'Installing the cryptography package for the JHS chain'
            $pipArgs = @()
            if ($script:PyPre) { $pipArgs += $script:PyPre }
            $pipArgs += @('-m', 'pip', 'install', '--user', '--quiet', 'cryptography')
            & $script:PyExe @pipArgs 2>&1 | Out-Null
        }

        $forgeArgs = @()
        if ($script:PyPre) { $forgeArgs += $script:PyPre }
        $forgeArgs += @($ForgeChainScript, '--out', $tlsCert, '--reuse-valid')
        $forgeOut = & $script:PyExe @forgeArgs 2>&1
        if ($LASTEXITCODE -ne 0) {
            Stop-WithError ("Could not mint the JHS TLS chain: " + (($forgeOut | Out-String).Trim()))
        }
        Set-Content -Path $JhsModeFile -Value '1'
        Write-Ok 'JHS TLS chain ready (forged eMudhra chain on 8443/9443)'
    }
    else {
        Remove-Item -Path $JhsModeFile -ErrorAction SilentlyContinue
    }

    Write-Step 'Restarting the DHCP/DNS/TLS helper'
    Stop-Helpers
    Start-Sleep -Seconds 1
    $log = Start-Helpers -TlsCert $tlsCert

    Write-Host ''
    if (Test-Path $log) { Get-Content -Path $log -Tail 25 }
    Write-Host ''
    Write-Ok 'Stack is up.'
    Write-Host "  logs:  Get-Content '$log' -Tail 40 -Wait"
    Write-Host "         Get-Content '$(Join-Path $TlsDir 'pass_front.log')' -Tail 40 -Wait"
    Write-Host '  next:  cold-boot the box (unplug power, wait 5 s, plug back in)'
    Write-Host '         then: .\windows\stb.ps1 unlock'
}

function Invoke-Stop {
    Write-Step 'Stopping helper and containers'
    Stop-Helpers
    Stop-Compose
    Write-Ok 'Stopped. The lab address and firewall rule are left in place; run cleanup to remove them.'
}

# GenieACS skips a SetParameterValues task when its cached value already equals
# the task value, and then deletes the task as done. After an earlier unlock
# (or if the box was reset) the cache can still say USBDebugging=true, so the
# queued true never reaches the box. Reset the cached value to false for the
# device with the newest setParameterValues task so the queued true is sent.
# The device id stays inside mongosh; nothing personal is printed.
function Reset-AcsUsbDebugCache {
    if (-not $script:Docker) { $script:Docker = Get-DockerExe }
    if (-not $script:Docker) { return $false }
    $js = 'const t=db.tasks.find({name:"setParameterValues"}).sort({timestamp:-1}).limit(1).toArray()[0];if(!t){print("cache_reset=none");quit(0);}const r=db.devices.updateOne({_id:t.device,"Device.JioSTB.USB.USBDebugging._type":"xsd:boolean"},{$set:{"Device.JioSTB.USB.USBDebugging._value":false,"Device.JioSTB.USB.USBDebugging._writable":true}});print("cache_reset="+r.modifiedCount);'
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        # Pipe via stdin: PS 5.1 strips embedded double quotes in native
        # --eval arguments passed to docker/mongosh.
        $out = @($js | & $script:Docker exec -i genieacs-mongo mongosh --quiet genieacs 2>$null)
        return (($out | Out-String) -match 'cache_reset=')
    }
    catch { return $false }
    finally { $ErrorActionPreference = $previous }
}

function Invoke-Unlock {
    if ($QueueOnly -and $WaitOnly) {
        Stop-WithError 'Use -QueueOnly or -WaitOnly, not both.'
    }

    Ensure-Adb

    $target = "${StbIp}:5555"

    if (-not $WaitOnly) {
        try {
            Invoke-RestMethod -Uri "$NbiUrl/devices/" -TimeoutSec 3 | Out-Null
        }
        catch {
            Stop-WithError "GenieACS is not reachable at $NbiUrl. Start it with: .\windows\stb.ps1 start"
        }

        $device = $DeviceId
        if (-not $device) {
            Write-Step 'Waiting for the box to check in (up to 2 min)'
            Write-Host '  If it is already on, power-cycle it: unplug the power plug, wait 5 s, plug it back in.'
            $out = Invoke-Acs @('wait', '--url', $NbiUrl, '--timeout', '120') -Quiet
            if ($out) { $device = (($out | Out-String).Trim()) }
            if (-not $device) {
                Write-Host ''
                Write-Host 'POWER_CYCLE_NOW=1'
                Write-Host "NEXT_INSTRUCTION=No box has checked in yet. Unplug the box's power, wait 5 seconds, plug it back in, then run unlock again."
                Stop-WithError 'No box checked in. Is the stack running and the cable in the LAN port?'
            }
        }
        $boxModel = 'unknown'
        $parts = @($device -split '-')
        if ($parts.Count -ge 3 -and $parts[1]) { $boxModel = $parts[1] }
        Write-Ok "Box: $boxModel"

        Write-Step 'Clearing queued tasks that could fault ahead of ours'
        Write-Ok ((Invoke-Acs @('clear', '--url', $NbiUrl, '--device', $device) | Out-String).Trim())

        Write-Step 'Queuing the ADB task'
        $queueArgs = @('queue', '--url', $NbiUrl, '--device', $device)
        if ($Jhs) { $queueArgs += '--jhs' }
        Write-Ok ((Invoke-Acs $queueArgs | Out-String).Trim())

        Write-Step 'Resetting the cached ADB flag so the queued task is delivered'
        if (Reset-AcsUsbDebugCache) {
            Write-Ok 'Cached ADB flag reset; the queued task will be sent at the next boot'
        }
        else {
            Write-Note 'Could not reset the GenieACS cache; the task is skipped if the box is already cached as USBDebugging=true.'
        }

        Write-Step 'Restarting the ACS so it reloads the task queue'
        Invoke-Docker @('restart', 'genieacs') | Out-Null
        Start-Sleep -Seconds 6

        if (Test-TcpPort $StbIp 5555) {
            Write-Ok 'ADB is already open'
            Write-Host 'ADB_ALREADY_OPEN=1'
            Clear-UnlockQueued
            if ($QueueOnly) { return }
        }
        elseif ($QueueOnly) {
            Set-UnlockQueued
            Write-Host ''
            Write-Host 'POWER_CYCLE_NOW=1'
            Write-Host "NEXT_INSTRUCTION=Unplug the box's power, wait 5 seconds, plug it back in. Then run: & $SelfPath unlock -WaitOnly"
            return
        }
    }

    if (-not (Test-TcpPort $StbIp 5555)) {
        Write-Host ''
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor Yellow
        Write-Host '   COLD-BOOT THE BOX NOW' -ForegroundColor Yellow
        Write-Host '   Unplug the 12 V power plug (not standby), wait 5 seconds,' -ForegroundColor Yellow
        Write-Host '   plug it back in. The task is applied during boot.' -ForegroundColor Yellow
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor Yellow
        Write-Host ''

        Write-Step "Waiting up to ${Wait}s for ADB on $target"
        if (-not (Wait-TcpPort $StbIp 5555 $Wait)) {
            Write-Host 'POWER_CYCLE_NOW=1'
            Stop-WithError 'ADB did not open. See README.md#troubleshooting (the box may have missed the Inform).'
        }
        Write-Ok 'Port 5555 is open'
        # Give Android TV SystemUI/Home time to finish loading so the
        # 'Allow USB debugging?' dialog is not swallowed during boot.
        Write-Step 'Waiting 15s for TV home screen to settle before connecting'
        Start-Sleep -Seconds 15
    }

    Write-Step 'Connecting'
    Connect-Adb $target -Prompt | Out-Null

    $model = ((& $script:Adb -s $target shell getprop ro.product.model) -join '').Trim()
    $build = ((& $script:Adb -s $target shell getprop ro.build.display.id) -join '').Trim()
    Write-Ok "ADB connected: $model ($build)"
    Enable-PersistentAdb $target
    Clear-UnlockQueued

    Write-Host ''
    Write-Host "Next:  .\windows\stb.ps1 clean"
}

function Set-CleanHomeApps([string]$Address) {
    $homeKeepApps = @(
        'com.netflix.ninja',
        'com.cxinventor.file.explorer',
        'app.netmirror.newtv',
        'io.gh.reisxd.tizentube.cobalt',
        'com.android.tv.settings'
    )
    $dockApps = @($homeKeepApps | Where-Object {
        ((Invoke-BoxShell $Address "pm path $_") -join "`n") -match 'package:'
    })

    $launchable = @()
    foreach ($cat in @('android.intent.category.LEANBACK_LAUNCHER', 'android.intent.category.LAUNCHER')) {
        $rows = @(Invoke-BoxShell $Address "cmd package query-activities --brief -a android.intent.action.MAIN -c $cat")
        foreach ($row in $rows) {
            if ($row -match '^\s*([A-Za-z0-9._]+)/') {
                $launchable += $matches[1]
            }
        }
    }
    $hiddenApps = @($launchable |
        Where-Object { $_ -and $_ -ne 'com.gathin.tvhome' -and ($homeKeepApps -notcontains $_) } |
        Sort-Object -Unique)

    # Ensure Jio Installer stays installed but hidden from the homescreen even
    # if a firmware reports its launcher alias differently.
    if ((((Invoke-BoxShell $Address 'pm path io.github.v0idspace.jioinstaller') -join "`n") -match 'package:') -and ($hiddenApps -notcontains 'io.github.v0idspace.jioinstaller')) {
        $hiddenApps = @($hiddenApps + 'io.github.v0idspace.jioinstaller' | Sort-Object -Unique)
    }

    $cfgObj = [ordered]@{}
    if (Test-Path -LiteralPath $LauncherConfig) {
        try {
            $parsed = Get-Content -LiteralPath $LauncherConfig -Raw | ConvertFrom-Json
            foreach ($prop in $parsed.PSObject.Properties) {
                $cfgObj[$prop.Name] = $prop.Value
            }
        }
        catch { }
    }
    $cfgObj['app_library'] = $true
    $cfgObj['tile_menu'] = $true
    $cfgObj['fill_dock'] = $false
    $cfgObj['dock_apps'] = @($dockApps)
    $cfgObj['hidden_apps'] = @($hiddenApps)

    $tmpCfg = Join-Path ([System.IO.Path]::GetTempPath()) 'jio-stb-tvhome-config.json'
    $cfgJson = ($cfgObj | ConvertTo-Json -Depth 6)
    [System.IO.File]::WriteAllText($tmpCfg, $cfgJson, (New-Object System.Text.UTF8Encoding($false)))

    Write-Step "Hiding extra homescreen apps (keeping $($dockApps.Count) pinned, nothing uninstalled)"
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $script:Adb -s $Address push $tmpCfg /sdcard/jio-stb-config.json 2>$null | Out-Null
        Invoke-BoxShell $Address 'content write --uri content://com.gathin.tvhome.theme/config.json < /sdcard/jio-stb-config.json' | Out-Null
        Invoke-BoxShell $Address 'rm -f /sdcard/jio-stb-config.json' | Out-Null
    }
    finally {
        $ErrorActionPreference = $previous
        Remove-Item -LiteralPath $tmpCfg -Force -ErrorAction SilentlyContinue
    }
    Invoke-BoxShell $Address 'am force-stop com.gathin.tvhome' | Out-Null
    # Android clears a package's accessibility services on force-stop, so
    # re-bind HomeKeyService + InputKeyService right after reloading config.json.
    Set-CleanHomeAccessibility $Address
    Invoke-BoxShell $Address 'settings put secure accessibility_enabled 1' | Out-Null
    Invoke-BoxShell $Address 'am start -W -n com.gathin.tvhome/.MainActivity' | Out-Null
    Write-Ok "Homescreen keeps: $($dockApps -join ', ') ($($hiddenApps.Count) hidden)"
}

function Get-UiDumpXml([string]$Address) {
    $remote = '/sdcard/jio-stb-ui.xml'
    $local = Join-Path ([System.IO.Path]::GetTempPath()) 'jio-stb-ui.xml'
    Invoke-BoxShell $Address "uiautomator dump $remote" | Out-Null
    $ok = Pull-RemoteFile $Address $remote $local
    Invoke-BoxShell $Address "rm -f $remote" | Out-Null
    if (-not $ok) { return $null }
    try {
        return [xml](Get-Content -LiteralPath $local -Raw)
    }
    catch {
        return $null
    }
    finally {
        Remove-Item -LiteralPath $local -Force -ErrorAction SilentlyContinue
    }
}

function Get-NodeCenter([System.Xml.XmlElement]$Node) {
    if (-not $Node -or -not $Node.bounds) { return $null }
    if ($Node.bounds -match '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') {
        return [pscustomobject]@{
            X = [int](([int]$matches[1] + [int]$matches[3]) / 2)
            Y = [int](([int]$matches[2] + [int]$matches[4]) / 2)
        }
    }
    return $null
}

function Tap-UiNode([string]$Address, [System.Xml.XmlElement]$Node) {
    $pt = Get-NodeCenter $Node
    if (-not $pt) { return $false }
    Invoke-BoxShell $Address "input tap $($pt.X) $($pt.Y)" | Out-Null
    return $true
}

function Enable-JioInstaller([string]$Address) {
    $installed = ((Invoke-BoxShell $Address 'pm path io.github.v0idspace.jioinstaller') -join "`n") -match 'package:'
    if (-not $installed) { return }

    Write-Step 'Enabling Jio Installer (local ADB authorization)'
    Invoke-BoxShell $Address 'am start -W -n io.github.v0idspace.jioinstaller/.ui.StatusActivity' | Out-Null
    $authorized = $false
    $connected = $false
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Seconds 2
        $xml = Get-UiDumpXml $Address
        if (-not $xml) { continue }
        $nodes = @($xml.SelectNodes('//node'))
        $allText = ($nodes | ForEach-Object { "$($_.text) $($_.GetAttribute('content-desc'))" }) -join ' '
        if ($allText -match '(?i)\bConnected\b' -and $allText -notmatch '(?i)Allow USB debugging') {
            $connected = $true
            break
        }
        $alwaysNode = $nodes | Where-Object {
            ($_.text -match '(?i)Always allow') -or ($_.GetAttribute('content-desc') -match '(?i)Always allow')
        } | Select-Object -First 1
        $allowNode = $nodes | Where-Object {
            ($_.GetAttribute('clickable') -eq 'true') -and ($_.text -match '(?i)^(allow|ok)$')
        } | Select-Object -First 1
        if ($alwaysNode -and $alwaysNode.GetAttribute('checked') -ne 'true') {
            Tap-UiNode $Address $alwaysNode | Out-Null
            Start-Sleep -Milliseconds 500
        }
        if ($allowNode) {
            Tap-UiNode $Address $allowNode | Out-Null
            $authorized = $true
            Start-Sleep -Seconds 2
        }
    }
    if ($connected) {
        Write-Ok 'Jio Installer enabled and connected to local ADB'
    }
    elseif ($authorized) {
        Write-Ok 'Jio Installer ADB prompt accepted (check status on first APK install)'
    }
    else {
        Write-Note "Could not auto-accept Jio Installer's USB debugging prompt; open Jio Installer once on the TV, tick 'Always allow' and press Allow."
    }

    Write-Step 'Setting Jio Installer as default APK installer in Cx File Explorer'
    $cxInstalled = ((Invoke-BoxShell $Address 'pm path com.cxinventor.file.explorer') -join "`n") -match 'package:'
    $appsRoot = $AppsDir
    if (-not $appsRoot) { $appsRoot = $env:APPS_DIR }
    if (-not $appsRoot) { $appsRoot = Join-Path $RepoRoot 'vendor\apps' }
    if (-not [System.IO.Path]::IsPathRooted($appsRoot)) { $appsRoot = Join-Path $RepoRoot $appsRoot }
    $seedApk = Join-Path $appsRoot 'jio-installer-v1.0.0.apk'
    if ($cxInstalled -and (Test-Path -LiteralPath $seedApk)) {
        $remoteApk = '/sdcard/Download/jio-installer-default.apk'
        $previous = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            & $script:Adb -s $Address push $seedApk $remoteApk 2>$null | Out-Null
        }
        finally {
            $ErrorActionPreference = $previous
        }
        Invoke-BoxShell $Address 'am force-stop com.cxinventor.file.explorer' | Out-Null
        Invoke-BoxShell $Address 'am start -W -n com.cxinventor.file.explorer/com.alphainventor.filemanager.activity.MainActivity' | Out-Null
        Start-Sleep -Seconds 2
        $xmlCx = Get-UiDumpXml $Address
        if ($xmlCx) {
            $dlNode = @($xmlCx.SelectNodes('//node')) | Where-Object { $_.text -eq 'Downloads' } | Select-Object -First 1
            if ($dlNode) {
                Tap-UiNode $Address $dlNode | Out-Null
                Start-Sleep -Seconds 1
            }
            else {
                $msNode = @($xmlCx.SelectNodes('//node')) | Where-Object { $_.text -eq 'Main storage' } | Select-Object -First 1
                if ($msNode) {
                    Tap-UiNode $Address $msNode | Out-Null
                    Start-Sleep -Seconds 1
                    $xmlMs = Get-UiDumpXml $Address
                    if ($xmlMs) {
                        $dNode = @($xmlMs.SelectNodes('//node')) | Where-Object { $_.text -eq 'Download' } | Select-Object -First 1
                        if ($dNode) { Tap-UiNode $Address $dNode | Out-Null; Start-Sleep -Seconds 1 }
                    }
                }
            }
        }
        $cxPicked = $false
        $xmlDl = Get-UiDumpXml $Address
        if ($xmlDl) {
            $apkNode = @($xmlDl.SelectNodes('//node')) | Where-Object { $_.text -eq 'jio-installer-default.apk' } | Select-Object -First 1
            if ($apkNode) {
                Tap-UiNode $Address $apkNode | Out-Null
                Start-Sleep -Seconds 1
                $xmlOpen = Get-UiDumpXml $Address
                if ($xmlOpen) {
                    $openNodes = @($xmlOpen.SelectNodes('//node'))
                    $pkgRows = @($openNodes | Where-Object { $_.text -eq 'Package installer' })
                    if ($pkgRows.Count -ge 2) {
                        # Second 'Package installer' row is Jio Installer (green icon).
                        Tap-UiNode $Address $pkgRows[1] | Out-Null
                        Start-Sleep -Milliseconds 600
                        $alwaysCx = @($openNodes | Where-Object {
                            ($_.GetAttribute('resource-id') -eq 'android:id/button1') -or ($_.text -match '(?i)^always$')
                        }) | Select-Object -First 1
                        if ($alwaysCx) {
                            Tap-UiNode $Address $alwaysCx | Out-Null
                            Start-Sleep -Seconds 1
                            $cxPicked = $true
                        }
                    }
                    else {
                        $openText = ($openNodes | ForEach-Object { $_.text }) -join ' '
                        if ($openText -match 'io\.github\.v0idspace\.jioinstaller|Jio Installer') {
                            $cxPicked = $true
                        }
                    }
                }
            }
        }
        Invoke-BoxShell $Address 'input keyevent KEYCODE_BACK' | Out-Null
        Invoke-BoxShell $Address "rm -f $remoteApk" | Out-Null
        if ($cxPicked) {
            Write-Ok 'Cx File Explorer APK default set to Jio Installer (Always)'
        }
        else {
            Write-Note "Could not auto-select Jio Installer in Cx File Explorer; open any APK, pick the second 'Package installer' (green icon) and tap 'ALWAYS'."
        }
    }

    Write-Step 'Setting Jio Installer as system-wide default APK installer'
    $resolveCmd = 'cmd package resolve-activity --brief -a android.intent.action.VIEW -d content://com.example/test.apk -t application/vnd.android.package-archive'
    $resolved = ((Invoke-BoxShell $Address $resolveCmd) | Select-Object -Last 1)
    if ($resolved -match '^io\.github\.v0idspace\.jioinstaller/') {
        Write-Ok 'Jio Installer is already the default APK installer'
    }
    else {
        # Use content:// (not file://): Android's package installer only matches
        # content://, so file:// falsely looks like Jio Installer is already default.
        Invoke-BoxShell $Address 'am start -a android.intent.action.VIEW -d content://com.example/test.apk -t application/vnd.android.package-archive' | Out-Null
        $picked = $false
        for ($j = 0; $j -lt 6; $j++) {
            Start-Sleep -Seconds 1
            $xml = Get-UiDumpXml $Address
            if (-not $xml) { continue }
            $nodes = @($xml.SelectNodes('//node'))
            $jioNode = $nodes | Where-Object { $_.text -match '(?i)Jio\s*Installer' } | Select-Object -First 1
            $alwaysBtn = $nodes | Where-Object {
                ($_.GetAttribute('clickable') -eq 'true') -and ($_.text -match '(?i)^always$')
            } | Select-Object -First 1
            if ($jioNode) {
                Tap-UiNode $Address $jioNode | Out-Null
                Start-Sleep -Milliseconds 600
                $xml2 = Get-UiDumpXml $Address
                if ($xml2) {
                    $alwaysBtn2 = @($xml2.SelectNodes('//node')) | Where-Object {
                        ($_.GetAttribute('clickable') -eq 'true') -and ($_.text -match '(?i)^always$')
                    } | Select-Object -First 1
                    if ($alwaysBtn2) {
                        Tap-UiNode $Address $alwaysBtn2 | Out-Null
                        $picked = $true
                        break
                    }
                }
            }
            elseif ($alwaysBtn) {
                Tap-UiNode $Address $alwaysBtn | Out-Null
                $picked = $true
                break
            }
        }
        # Allow Android time to flush package-restrictions.xml before rebooting.
        Start-Sleep -Seconds 3
        $resolvedAfter = ((Invoke-BoxShell $Address $resolveCmd) | Select-Object -Last 1)
        if ($resolvedAfter -match '^io\.github\.v0idspace\.jioinstaller/') {
            Write-Ok 'Jio Installer set as default APK installer'
        }
        elseif ($picked) {
            Write-Ok 'Selected Jio Installer as default (confirm once on first APK if prompted)'
        }
        else {
            Write-Note "Android did not auto-bind the APK handler; on your first APK in Cx File Explorer, pick 'Jio Installer' -> 'Always'."
        }
    }

    Invoke-BoxShell $Address 'am start -W -a android.intent.action.MAIN -c android.intent.category.HOME' | Out-Null
}

function Invoke-Clean {
    Ensure-Adb

    $address = Get-BoxAddress

    Connect-Adb $address -Prompt | Out-Null
    Enable-PersistentAdb $address

    if (-not (Test-Path $LauncherApk)) {
        Stop-WithError "Launcher APK missing at: $LauncherApk"
    }
    if (-not (Test-Path $LauncherConfig)) {
        Stop-WithError "Launcher config missing at: $LauncherConfig"
    }

    $backupDir = Backup-BoxState $address

    Write-Step 'Installing CleanYourTV v3.6.0'
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $installOut = @(& $script:Adb -s $address install -r $LauncherApk 2>&1)
        $installCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    if ($installCode -ne 0 -or (($installOut | Out-String) -notmatch 'Success')) {
        Stop-WithError 'CleanYourTV could not be installed.'
    }
    $dump = (Invoke-BoxShell $address 'dumpsys package com.gathin.tvhome') -join "`n"
    if ($dump -match 'versionCode=(\d+)') {
        $versionCode = [int]$matches[1]
        if ($versionCode -ne 15) {
            Stop-WithError "CleanYourTV versionCode is $versionCode, expected 15 (v3.6.0)."
        }
    }
    else {
        Stop-WithError 'Could not read the installed CleanYourTV versionCode.'
    }
    Write-Ok 'Installed CleanYourTV v3.6.0 (versionCode 15, HOME priority 1000)'

    Write-Step 'Pushing CleanYourTV config.json (app_library + tile_menu)'
    Invoke-BoxShell $address 'mkdir -p /data/local/tmp/jio-tvhome 2>/dev/null' | Out-Null
    $ErrorActionPreference = 'Continue'
    try {
        & $script:Adb -s $address push $LauncherConfig /data/local/tmp/jio-tvhome/config.json 2>$null | Out-Null
        $pushCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    if ($pushCode -ne 0) {
        Stop-WithError 'Could not push CleanYourTV config.json to the box.'
    }
    Invoke-BoxShell $address 'content write --uri content://com.gathin.tvhome.theme/config.json < /data/local/tmp/jio-tvhome/config.json' | Out-Null
    $revision = [string][int]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
    Invoke-BoxShell $address "echo $revision | content write --uri content://com.gathin.tvhome.theme/theme_revision" | Out-Null
    Invoke-BoxShell $address 'rm -rf /data/local/tmp/jio-tvhome' | Out-Null
    $configRaw = (Invoke-BoxShell $address 'content read --uri content://com.gathin.tvhome.theme/config.json') -join "`n"
    $configOk = $false
    try {
        $cfg = $configRaw | ConvertFrom-Json
        $configOk = ($cfg.app_library -eq $true -and $cfg.tile_menu -eq $true)
    }
    catch { }
    if (-not $configOk) {
        Stop-WithError 'CleanYourTV config.json was not accepted by ThemeProvider.'
    }
    Write-Ok 'CleanYourTV config: app_library=true, tile_menu=true'

    Write-Step 'Granting CleanYourTV permissions and GuardRevival'
    foreach ($permission in @(
            'android.permission.ACCESS_FINE_LOCATION',
            'android.permission.ACCESS_COARSE_LOCATION',
            'android.permission.WRITE_SECURE_SETTINGS')) {
        Invoke-BoxShell $address "pm grant com.gathin.tvhome $permission" | Out-Null
    }
    $autoOps = @()
    foreach ($op in @('AUTO_START', 'APP_AUTO_START')) {
        $probe = ((Invoke-BoxShell $address "appops get com.gathin.tvhome $op") -join ' ')
        if ($probe -match 'Unknown operation') {
            $autoOps += "$op (not defined)"
            continue
        }
        Invoke-BoxShell $address "appops set com.gathin.tvhome $op allow" | Out-Null
        $autoOps += $op
    }
    Invoke-BoxShell $address 'appops write-settings' | Out-Null
    Invoke-BoxShell $address 'cmd notification allow_listener com.gathin.tvhome/.GuardRevival' | Out-Null
    Invoke-BoxShell $address 'settings put secure user_setup_complete 1' | Out-Null
    Invoke-BoxShell $address 'settings put secure tv_user_setup_complete 1' | Out-Null
    Write-Ok 'Location, WRITE_SECURE_SETTINGS and GuardRevival granted'
    if ($autoOps -match 'not defined') {
        Write-Note ('Auto-start appops: ' + ($autoOps -join ', '))
    }

    Write-Step 'Starting CleanYourTV before removing the stock launcher'
    Invoke-BoxShell $address 'am start -W -n com.gathin.tvhome/.MainActivity' | Out-Null

    Write-Step 'Uninstalling Jio bloat, OTA/telemetry, command-push and OTT apps for user 0'
    $uninstallPackages = @(Get-BoxPackages 'core') + @(Get-BoxPackages 'ott')
    if ($uninstallPackages.Count -eq 0) {
        Stop-WithError "No core or ott packages in $PackagesFile"
    }
    $jhs = Test-JhsBox $address
    if ($jhs) {
        Write-Note 'JHS-series box: keeping the TR-069 client (jhs_keep role); it re-opens ADB :5555 on every cold boot'
    }
    $removed = 0
    foreach ($package in $uninstallPackages) {
        if ($jhs -and (Test-JhsProtectedPackage $package)) { continue }
        $out = (Invoke-BoxShell $address "pm uninstall --user 0 $package") -join ' '
        if ($out -match 'Success') { $removed++ }
        Invoke-BoxShell $address "am force-stop $package" | Out-Null
    }
    Write-Ok "Uninstalled $removed package(s) for user 0 (Netflix kept)"

    Write-Step 'Disabling Jio STB Settings so Wi-Fi/Settings open stock Android TV Settings'
    $disabled = 0
    foreach ($package in @(Get-BoxPackages 'disable')) {
        $out = (Invoke-BoxShell $address "pm disable-user --user 0 $package") -join ' '
        if ($out -match 'disabled') { $disabled++ }
        Invoke-BoxShell $address "am force-stop $package" | Out-Null
    }
    Write-Ok "Disabled $disabled package(s)"

    Write-Step 'Locking CleanYourTV as Home and binding HomeKeyService + InputKeyService'
    Invoke-BoxShell $address 'pm enable com.gathin.tvhome' | Out-Null
    Invoke-BoxShell $address 'cmd package set-home-activity --user 0 com.gathin.tvhome/.MainActivity' | Out-Null
    Set-CleanHomeAccessibility $address
    Invoke-BoxShell $address 'settings put secure accessibility_enabled 1' | Out-Null
    Invoke-BoxShell $address 'settings put secure screensaver_components com.gathin.tvhome/.ClockDream' | Out-Null
    Invoke-BoxShell $address 'settings put secure screensaver_enabled 1' | Out-Null
    $homeNow = ((Invoke-BoxShell $address 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME') | Select-Object -Last 1)
    if ($null -eq $homeNow) { $homeNow = '' }
    $homeNow = ([string]$homeNow).Trim()
    if ($homeNow -notmatch '^com\.gathin\.tvhome/') {
        Stop-WithError "Home did not lock to CleanYourTV (got '$homeNow')."
    }
    Write-Ok "Home locked to $homeNow"

    Write-Step 'Setting OTA off, AdGuard Private DNS and inactivity sleep off'
    Set-BoxSetting $address 'global' 'ota_disable_automatic_update' '1'
    Set-BoxSetting $address 'global' 'private_dns_mode' 'hostname'
    Set-BoxSetting $address 'global' 'private_dns_specifier' 'dns.adguard-dns.com'
    Set-BoxSetting $address 'system' 'screen_off_timeout' '2147483647'
    Set-BoxSetting $address 'global' 'stay_on_while_plugged_in' '7'
    Set-BoxSetting $address 'secure' 'sleep_timeout' '-1'
    Set-BoxSetting $address 'secure' 'screensaver_activate_on_sleep' '0'
    Enable-PersistentAdb $address
    Write-Ok 'OTA frozen, AdGuard DNS set, inactivity sleep off, ADB persistent'

    Install-OptionalApps $address $backupDir
    Enable-JioInstaller $address
    Set-CleanHomeApps $address

    if ($NoReboot) {
        Write-Note 'Skipped reboot (-NoReboot). Reboot the box, then run: .\windows\stb.ps1 verify'
    }
    else {
        if (-not (Restart-BoxAndWait $address)) {
            Stop-WithError 'ADB did not come back after the reboot. Wake the box, then run: .\windows\stb.ps1 verify'
        }
        Write-Ok 'Box rebooted and ADB is back'
        Connect-Adb $address -Prompt | Out-Null
        $result = Invoke-BoxVerification $address
        if ($result.Fail -gt 0) {
            Write-Note "Verification reported $($result.Fail) failure(s); see verify.txt and screenshots."
        }
    }

    Write-Host ''
    Write-Host 'Done. Clean home, stock Settings, AdGuard DNS and sleep-off are applied.'
    Write-Host "  Verify again:  .\windows\stb.ps1 verify"
    Write-Host "  Rollback:      .state\backups\$(Split-Path -Leaf $backupDir)\rollback.ps1"
}

function Invoke-Verify {
    Ensure-Adb
    $address = Get-BoxAddress
    Connect-Adb $address -Prompt | Out-Null
    $result = Invoke-BoxVerification $address
    if ($result.Fail -gt 0) {
        Stop-WithError "Verification failed ($($result.Fail) check(s)). See .state\backups\$(Split-Path -Leaf (Split-Path -Parent $result.Report))\verify.txt"
    }
    Write-Ok 'All verification checks passed'
}

function Invoke-Restore {
    Ensure-Adb

    $address = Get-BoxAddress

    Connect-Adb $address -Prompt | Out-Null

    $info = Get-BoxBackupDir $address
    $backupDir = $info.Path
    if (-not (Test-Path -LiteralPath (Join-Path $backupDir 'rollback.ps1'))) {
        $latest = Get-LatestBackupDir
        if ($latest -and (Test-Path -LiteralPath (Join-Path $latest 'rollback.ps1'))) {
            $backupDir = $latest
        }
    }
    $rollback = Join-Path $backupDir 'rollback.ps1'
    if (Test-Path -LiteralPath $rollback) {
        Write-Step "Running per-unit rollback: .state\backups\$(Split-Path -Leaf $backupDir)\rollback.ps1"
        & $rollback -Target $address -Adb $script:Adb
        Write-Ok 'Per-unit rollback finished'
        return
    }

    Write-Note 'No per-unit backup found; restoring manifest packages and default settings.'
    $stockLauncher = @(Get-BoxPackagesByRole 'core' 'stock_launcher') | Select-Object -First 1
    $packages = @(Get-BoxPackages 'core') + @(Get-BoxPackages 'ott') + @(Get-BoxPackages 'disable')

    Write-Step 'Reinstalling and re-enabling packages'
    foreach ($package in $packages) {
        Invoke-BoxShell $address "cmd package install-existing --user 0 $package" | Out-Null
        Invoke-BoxShell $address "pm enable --user 0 $package" | Out-Null
    }

    if ($stockLauncher) {
        Write-Step 'Restoring the stock Jio launcher'
        Invoke-BoxShell $address "cmd package install-existing --user 0 $stockLauncher" | Out-Null
        Invoke-BoxShell $address "pm enable --user 0 $stockLauncher" | Out-Null
        $component = ((Invoke-BoxShell $address "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME $stockLauncher") | Select-Object -Last 1)
        if ($null -eq $component) { $component = '' }
        $component = ([string]$component).Trim()
        if ($component -match '/') {
            Invoke-BoxShell $address "cmd package set-home-activity --user 0 $component" | Out-Null
        }
    }

    Invoke-BoxShell $address 'settings put global ota_disable_automatic_update 0' | Out-Null
    Invoke-BoxShell $address 'settings delete global private_dns_mode; settings delete global private_dns_specifier' | Out-Null
    Invoke-BoxShell $address 'settings put system screen_off_timeout 600000' | Out-Null
    Invoke-BoxShell $address 'settings put global stay_on_while_plugged_in 0' | Out-Null
    Invoke-BoxShell $address 'settings delete secure sleep_timeout' | Out-Null
    Invoke-BoxShell $address 'settings put secure screensaver_activate_on_sleep 1' | Out-Null
    Invoke-BoxShell $address 'settings put secure enabled_accessibility_services null; settings put secure accessibility_enabled 0' | Out-Null
    Invoke-BoxShell $address 'settings put secure screensaver_components null; settings put secure screensaver_enabled 0' | Out-Null
    Invoke-BoxShell $address 'am start -W -a android.intent.action.MAIN -c android.intent.category.HOME' | Out-Null

    Write-Ok 'Stock launcher restored and packages re-enabled'
    Write-Host '  CleanYourTV is still installed. Remove it with:'
    Write-Host "    adb -s $address uninstall com.gathin.tvhome"
}

function Invoke-Connect {
    Ensure-Adb

    $address = $Target
    if (-not $address) {
        $found = (& $script:Adb mdns services 2>$null | Select-String '_adb\._tcp' | Select-Object -First 1)
        if ($found) {
            $address = ($found.ToString() -split '\s+')[-1]
        }
    }

    if (-not $address) {
        Stop-WithError "Box not found over mDNS. Pass its address: .\windows\stb.ps1 connect -Target 192.168.10.2:5555"
    }

    Write-Step "Connecting to $address"
    Connect-Adb $address -Prompt | Out-Null
    & $script:Adb devices -l
}

function Invoke-Cleanup {
    if (-not (Test-Admin)) {
        Stop-WithError "Run this from an administrator PowerShell window (right-click PowerShell -> Run as administrator)."
    }

    Write-Step 'Stopping helper and containers'
    Stop-Helpers
    Stop-Compose

    Write-Step 'Removing the temporary firewall rules'
    Remove-FirewallRules
    Write-Ok 'firewall rules removed'

    Write-Step 'Restoring normal wired networking'
    Restore-NetworkState
    Clear-UnlockQueued
    Remove-Item -Path $JhsModeFile -ErrorAction SilentlyContinue

    Write-Host ''
    Write-Ok 'Done. You can unplug the cable and move it back to the router.'
}

function Invoke-Doctor {
    function Add-Pass([string]$Message) { Write-Host "  PASS  $Message" -ForegroundColor Green; $script:DoctorPass++ }
    function Add-Warn([string]$Message) { Write-Host "  WARN  $Message" -ForegroundColor Yellow; $script:DoctorWarn++ }
    function Add-Fail([string]$Message) { Write-Host "  FAIL  $Message" -ForegroundColor Red; $script:DoctorFail++ }

    $script:DoctorPass = 0
    $script:DoctorWarn = 0
    $script:DoctorFail = 0

    Write-Host ''
    Write-Host 'Jio STB doctor (Windows)' -ForegroundColor Cyan
    Write-Host '========================'

    Write-Host ''
    Write-Host 'Tools'
    if (Test-Admin) { Add-Pass 'running as administrator' } else { Add-Warn 'not elevated (setup/cleanup need admin)' }

    $script:Docker = Get-DockerExe
    if ($script:Docker) { Add-Pass "docker: $($script:Docker)" } else { Add-Fail 'docker not found' }

    $script:Adb = Resolve-Adb
    if ($script:Adb) { Add-Pass "adb: $($script:Adb)" } else { Add-Fail 'adb not found' }

    $python = Find-Python
    if ($python -and $python.HasAes) { Add-Pass "python + pycryptodome: $($python.Exe)" }
    elseif ($python) { Add-Fail 'pycryptodome missing' }
    else { Add-Fail 'python 3 not found' }

    Write-Host ''
    Write-Host 'Docker'
    if (Test-DockerReady) {
        Add-Pass 'daemon reachable'
        if (Test-DockerLinux) { Add-Pass 'Linux containers' } else { Add-Warn 'Windows containers selected' }
        & $script:Docker compose version 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { Add-Pass 'docker compose plugin' } else { Add-Fail 'docker compose plugin missing' }
        foreach ($name in @('genieacs', 'genieacs-mongo')) {
            $running = (& $script:Docker ps --format '{{.Names}}' 2>$null) -contains $name
            if ($running) { Add-Pass "container $name running" } else { Add-Warn "container $name not running" }
        }
    }
    else {
        Add-Warn 'daemon not reachable (start Docker Desktop)'
    }

    Write-Host ''
    Write-Host 'Direct cable'
    $alias = $InterfaceAlias
    if (-not $alias) {
        $wired = Find-WiredAdapter
        if ($wired) { $alias = $wired.Name }
    }
    if ($alias) {
        Add-Pass "Ethernet adapter: $alias"
        if (Test-LabAddress $alias) { Add-Pass "$LabIp/24 present" }
        else { Add-Warn "$LabIp/24 missing (run setup)" }
        $fw = @(Get-NetFirewallRule -DisplayName "$FirewallName*" -ErrorAction SilentlyContinue)
        if ($fw.Count -gt 0) { Add-Pass 'firewall rules present' } else { Add-Warn 'firewall rules missing (run setup)' }
    }
    else {
        Add-Fail 'no wired Ethernet adapter'
    }

    Write-Host ''
    Write-Host 'Local server'
    if (Test-TcpPort '127.0.0.1' 7557) { Add-Pass 'NBI on :7557' } else { Add-Warn 'NBI not listening (run start)' }
    if (Test-TcpPort '127.0.0.1' 8443) { Add-Pass 'TLS front-end on :8443' } else { Add-Warn 'TLS front-end not listening' }
    $udp67 = @(Get-NetUDPEndpoint -LocalPort 67 -ErrorAction SilentlyContinue)
    if ($udp67.Count -gt 0) {
        $owner = Get-Process -Id $udp67[0].OwningProcess -ErrorAction SilentlyContinue
        if ($owner -and $owner.ProcessName -like 'python*') { Add-Pass 'DHCP on :67 (helper)' }
        else { Add-Warn "UDP 67 is held by $($owner.ProcessName); stop it or the helper cannot bind" }
    }
    else { Add-Warn 'DHCP helper not listening' }

    $udp53 = @(Get-NetUDPEndpoint -LocalPort 53 -ErrorAction SilentlyContinue)
    if ($udp53.Count -gt 0) {
        $owner = Get-Process -Id $udp53[0].OwningProcess -ErrorAction SilentlyContinue
        if ($owner -and $owner.ProcessName -like 'python*') { Add-Pass 'DNS on :53 (helper)' }
        else { Add-Warn "UDP 53 is held by $($owner.ProcessName); stop it or the helper cannot bind" }
    }
    else { Add-Warn 'DNS helper not listening' }

    $tcp80 = @(Get-NetTCPConnection -LocalPort 80 -State Listen -ErrorAction SilentlyContinue)
    if ($tcp80.Count -gt 0) {
        $owner = Get-Process -Id $tcp80[0].OwningProcess -ErrorAction SilentlyContinue
        if ($owner -and $owner.ProcessName -like 'python*') { Add-Pass 'HTTP 204 responder on :80' }
        else { Add-Warn "TCP 80 is held by $($owner.ProcessName); the connectivity check may fail" }
    }
    else { Add-Warn 'HTTP 204 responder not listening' }

    Write-Host ''
    Write-Host 'Box'
    if (Test-Connection -ComputerName $StbIp -Count 1 -Quiet -ErrorAction SilentlyContinue) {
        Add-Pass "$StbIp answers ping"
        if (Test-TcpPort $StbIp 5555) { Add-Pass 'ADB port 5555 open' }
        else { Add-Warn 'ADB port 5555 closed (run unlock)' }
    }
    else {
        Add-Warn "$StbIp not reachable (cable plugged in? box power-cycled?)"
    }

    $hasDevice = $false
    if ($script:Adb) {
        $previous = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $devices = @(& $script:Adb devices 2>$null | Where-Object { $_ -match '\sdevice$' })
        }
        finally {
            $ErrorActionPreference = $previous
        }
        if ($devices.Count -gt 0) { $hasDevice = $true; Add-Pass 'adb has an authorised device' }
        else { Add-Warn 'adb has no authorised device' }
    }

    Write-Host ''
    Write-Host '----------------------------------------------'
    Write-Host ("  {0} pass, {1} warn, {2} fail" -f $script:DoctorPass, $script:DoctorWarn, $script:DoctorFail)

    Write-Host ''
    Write-Host 'Next step'
    if (-not $script:Docker -or -not $script:Adb -or -not $python) {
        Write-Host '  .\windows\stb.ps1 setup'
    }
    elseif (-not $alias -or -not (Test-LabAddress $alias)) {
        Write-Host '  .\windows\stb.ps1 setup'
    }
    elseif (-not (Test-TcpPort '127.0.0.1' 7557)) {
        Write-Host '  .\windows\stb.ps1 start'
    }
    elseif (-not (Test-Connection -ComputerName $StbIp -Count 1 -Quiet -ErrorAction SilentlyContinue)) {
        Write-Host "  plug the cable into the box's LAN port, then power-cycle the box"
    }
    elseif (-not (Test-TcpPort $StbIp 5555)) {
        Write-Host '  .\windows\stb.ps1 unlock'
    }
    elseif (-not $hasDevice) {
        Write-Host '  .\windows\stb.ps1 unlock -WaitOnly'
    }
    else {
        Write-Host '  .\windows\stb.ps1 clean'
    }
    Write-Host ''

    if ($script:DoctorFail -gt 0) { exit 1 }
    exit 0
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

if (-not (Test-WindowsHost)) {
    if ($Action -eq 'help') {
        Show-Help
        exit 0
    }
    Write-Host 'This script is for Windows. On Linux use scripts/*.sh instead.' -ForegroundColor Red
    exit 2
}

if (($Action -eq 'setup' -or $Action -eq 'cleanup') -and -not (Test-Admin)) {
    Write-Host 'Requesting administrator rights...' -ForegroundColor Yellow
    $exe = (Get-Process -Id $PID).Path
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'), '-Action', $Action, '-PauseOnExit')
    if ($InterfaceAlias) { $arguments += @('-InterfaceAlias', ('"' + $InterfaceAlias + '"')) }
    if ($NoInstall) { $arguments += '-NoInstall' }
    Start-Process -FilePath $exe -Verb RunAs -ArgumentList $arguments
    exit
}

switch ($Action) {
    'setup'   { Invoke-Setup }
    'start'   { Invoke-Start }
    'stop'    { Invoke-Stop }
    'unlock'  { Invoke-Unlock }
    'clean'   { Invoke-Clean }
    'verify'  { Invoke-Verify }
    'restore' { Invoke-Restore }
    'connect' { Invoke-Connect }
    'cleanup' { Invoke-Cleanup }
    'doctor'  { Invoke-Doctor }
    'next'    { Show-Next }
    'help'    { Show-Help }
    default   { Show-Help }
}

if ($PauseOnExit) { Read-Host 'Press Enter to close' | Out-Null }

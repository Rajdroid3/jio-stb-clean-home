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
    [ValidateSet('setup', 'start', 'stop', 'unlock', 'clean', 'restore', 'connect', 'cleanup', 'doctor', 'next', 'help')]
    [string]$Action = 'help',

    [string]$InterfaceAlias = '',
    [string]$Target = '',
    [string]$DeviceId = '',
    [switch]$Strict,
    [switch]$NoInstall,
    [switch]$PauseOnExit,
    [switch]$QueueOnly,
    [switch]$WaitOnly,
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
$StateDir = Join-Path $RepoRoot '.state'
$PackagesFile = Join-Path $RepoRoot 'packages.txt'
$NetworkStateFile = Join-Path $StateDir 'windows-network.json'
$HelperPidFile = Join-Path $StateDir 'windows-helper.pid'
$AcsScript = Join-Path $RepoRoot 'scripts\acs.py'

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
  .\windows\stb.ps1 unlock    Queue the ADB task and wait for the box. On
                              connect, make Developer Options + ADB persist.
  .\windows\stb.ps1 clean     Install CleanYourTV and disable ads/telemetry/OTA.
  .\windows\stb.ps1 restore   Put the stock launcher and packages back.
  .\windows\stb.ps1 connect   Connect ADB to the box over the LAN.
  .\windows\stb.ps1 stop      Stop the helper and containers (keep the network).
  .\windows\stb.ps1 cleanup   Stop everything and restore the laptop's network.
  .\windows\stb.ps1 doctor    Read-only check with a "next step" hint.
  .\windows\stb.ps1 next      Machine-readable state + next action (for agents).
  .\windows\stb.ps1 unlock -QueueOnly   Queue the task, then stop and tell you to reboot.
  .\windows\stb.ps1 unlock -WaitOnly    Wait for port 5555 and connect (after the reboot).

Options:
  -InterfaceAlias "Ethernet"   Pick the adapter if auto-detect is wrong.
  -Target 192.168.10.2:5555    ADB address for clean/restore/connect.
  -DeviceId <genieacs-id>      Skip the "wait for the box" step.
  -Strict                      Also disable Jio Store and the promo apps.
  -NoInstall                   Do not install anything with winget.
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

function Test-DockerReady {
    if (-not $script:Docker) { return $false }
    & $script:Docker info 2>$null | Out-Null
    return ($LASTEXITCODE -eq 0)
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
        $desktop = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'
        if (Test-Path $desktop) { Start-Process $desktop | Out-Null }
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
    $arguments += @('-u', ('"' + $ethServer + '"'))

    $proc = Start-Process -FilePath $script:PyExe -ArgumentList $arguments `
        -WorkingDirectory $GuideDir -RedirectStandardOutput $log -RedirectStandardError $errLog `
        -WindowStyle Hidden -PassThru

    Set-Content -Path $HelperPidFile -Value $proc.Id
    Start-Sleep -Seconds 3
    return $log
}

function Get-AdbState([string]$Address) {
    & $script:Adb disconnect $Address 2>$null | Out-Null
    & $script:Adb connect $Address 2>$null | Out-Null
    Start-Sleep -Milliseconds 800

    $lines = & $script:Adb devices 2>$null
    foreach ($line in $lines) {
        if ($line -match '^(\S+)\s+(\S+)') {
            if ($matches[1] -eq $Address) { return $matches[2] }
        }
    }
    return 'unknown'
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
            $state = Get-AdbState $Address
            if ($state -eq 'device') { break }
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
    if (Test-UnlockQueued) { $queued = 'yes' } else { $queued = 'no' }

    $target = "${StbIp}:5555"
    $devState = 'no'
    if ($script:Adb) {
        foreach ($row in @(& $script:Adb devices 2>$null)) {
            $fields = $row -split '\s+'
            if ($fields.Count -ge 2 -and $fields[0] -eq $target) { $devState = $fields[1]; break }
        }
    }

    $model = 'unknown'
    $clean = 'no'
    if ($devState -eq 'device') {
        $m = ((& $script:Adb -s $target shell getprop ro.product.model 2>$null) -join '').Trim()
        if ($m) { $model = $m }
        & $script:Adb -s $target shell pm path com.gathin.tvhome 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $homeActivity = ((& $script:Adb -s $target shell 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME' 2>$null) -join "`n").Trim()
            if ($homeActivity -match 'com\.gathin\.tvhome') { $clean = 'yes' }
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
        $nextInstruction = 'Install the clean home and disable ads, telemetry and OTA.'
    }
    else {
        $nextAction = 'done'
        $nextInstruction = 'The box is already cleaned. Nothing else to do.'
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

    Write-Step 'Restarting the DHCP/DNS/TLS helper'
    Stop-Helpers
    Start-Sleep -Seconds 1
    $log = Start-Helpers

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
        Write-Ok "Box: $device"

        Write-Step 'Clearing queued tasks that could fault ahead of ours'
        Write-Ok ((Invoke-Acs @('clear', '--url', $NbiUrl, '--device', $device) | Out-String).Trim())

        Write-Step 'Queuing the ADB task'
        Write-Ok ((Invoke-Acs @('queue', '--url', $NbiUrl, '--device', $device) | Out-String).Trim())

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

function Invoke-Clean {
    Ensure-Adb

    $address = Get-BoxAddress

    Connect-Adb $address -Prompt | Out-Null
    Enable-PersistentAdb $address

    if (-not (Test-Path $LauncherApk)) {
        Stop-WithError "Launcher APK missing at: $LauncherApk"
    }

    Write-Step 'Installing CleanYourTV'
    $installed = (& $script:Adb -s $address shell pm path com.gathin.tvhome 2>$null) -join "`n"
    if ($installed -match 'package:') {
        Write-Ok 'Already installed'
    }
    else {
        & $script:Adb -s $address install -r $LauncherApk | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Stop-WithError 'CleanYourTV could not be installed.'
        }
        Write-Ok 'Installed'
    }

    Write-Step 'Making it the home screen'
    & $script:Adb -s $address shell 'pm enable com.gathin.tvhome' 2>$null | Out-Null
    & $script:Adb -s $address shell 'cmd package set-home-activity --user 0 com.gathin.tvhome/.MainActivity' 2>$null | Out-Null
    & $script:Adb -s $address shell 'settings put secure enabled_accessibility_services com.gathin.tvhome/.HomeKeyService' 2>$null | Out-Null
    & $script:Adb -s $address shell 'settings put secure accessibility_enabled 1' 2>$null | Out-Null
    & $script:Adb -s $address shell 'settings put secure screensaver_components com.gathin.tvhome/.ClockDream' 2>$null | Out-Null
    & $script:Adb -s $address shell 'settings put secure screensaver_enabled 1' 2>$null | Out-Null

    Write-Step 'Removing the stock Jio launcher for this user (reversible)'
    & $script:Adb -s $address shell 'pm uninstall --user 0 com.iwedia.ui.rjio.launcher.reliance' 2>$null | Out-Null
    & $script:Adb -s $address shell 'am force-stop com.gathin.tvhome; input keyevent KEYCODE_HOME' 2>$null | Out-Null

    $homeActivity = ((& $script:Adb -s $address shell 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME' 2>$null) -join "`n").Trim()
    Write-Ok "Home is now: $homeActivity"

    Write-Step 'Applying the ad/telemetry/OTA lockdown'

    $core = @(Get-BoxPackages 'core')
    $strictPackages = @(Get-BoxPackages 'strict')
    if ($core.Count -eq 0) {
        Stop-WithError "No core packages in $PackagesFile"
    }

    $packages = $core
    if ($Strict) { $packages = $core + $strictPackages }

    $disabled = 0
    foreach ($package in $packages) {
        & $script:Adb -s $address shell "pm disable-user --user 0 $package" 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { $disabled++ }
        & $script:Adb -s $address shell "am force-stop $package" 2>$null | Out-Null
    }

    & $script:Adb -s $address shell 'settings put global ota_disable_automatic_update 1' 2>$null | Out-Null

    Write-Ok "Disabled $disabled package(s); automatic OTA updates off"
    if ($Strict) { Write-Ok 'Strict mode: Jio Store and promo apps disabled' }

    Write-Host ''
    Write-Host 'Done. Reboot the box once and confirm it lands on the clean home.'
    Write-Host "  Restore everything with:  .\windows\stb.ps1 restore"
}

function Invoke-Restore {
    Ensure-Adb

    $address = Get-BoxAddress

    Connect-Adb $address -Prompt | Out-Null

    Write-Step 'Restoring the stock Jio launcher'
    & $script:Adb -s $address shell 'cmd package install-existing com.iwedia.ui.rjio.launcher.reliance' 2>$null | Out-Null
    & $script:Adb -s $address shell 'pm enable com.iwedia.ui.rjio.launcher.reliance' 2>$null | Out-Null

    Write-Step 'Re-enabling packages'
    # restore re-enables everything the manifest knows about, strict included.
    $packages = @(Get-BoxPackages 'core') + @(Get-BoxPackages 'strict')
    foreach ($package in $packages) {
        & $script:Adb -s $address shell "pm enable $package" 2>$null | Out-Null
    }

    & $script:Adb -s $address shell 'settings put global ota_disable_automatic_update 0' 2>$null | Out-Null
    & $script:Adb -s $address shell 'settings put secure enabled_accessibility_services null; settings put secure accessibility_enabled 0' 2>$null | Out-Null
    & $script:Adb -s $address shell 'settings put secure screensaver_components null; settings put secure screensaver_enabled 0' 2>$null | Out-Null
    & $script:Adb -s $address shell 'cmd package set-home-activity --user 0 com.iwedia.ui.rjio.launcher.reliance/com.iwedia.ui.rjio.launcher.ui.intro.IntroActivity' 2>$null | Out-Null
    & $script:Adb -s $address shell 'am start -W -a android.intent.action.MAIN -c android.intent.category.HOME' 2>$null | Out-Null

    Write-Ok 'Stock launcher restored and packages re-enabled'
    Write-Host "  CleanYourTV is still installed. Remove it with:"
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
        $devices = @(& $script:Adb devices 2>$null | Where-Object { $_ -match '\sdevice$' })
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
    'restore' { Invoke-Restore }
    'connect' { Invoke-Connect }
    'cleanup' { Invoke-Cleanup }
    'doctor'  { Invoke-Doctor }
    'next'    { Show-Next }
    'help'    { Show-Help }
    default   { Show-Help }
}

if ($PauseOnExit) { Read-Host 'Press Enter to close' | Out-Null }

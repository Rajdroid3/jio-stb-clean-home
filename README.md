# Jio STB Clean Home

Turn a JioFiber set-top box into an **ad-free box with a clean launcher** — with
one laptop, one LAN cable, and about 15 minutes.

No root on the box. No firmware flashing. Netflix stays; Jio bloat and the other
preinstalled OTT apps are removed for your user. Everything is reversible with a
per-unit backup and rollback script.

![The flow: stock Jio launcher, three steps, clean home](docs/img/flow.gif)

*An explainer built from screenshots of two real boxes — not a screen recording.*

---

## How to use this

The easiest way needs nothing but a chat window — and it is **free**:

1. Open [opencode](https://opencode.ai) and pick the **DeepSeek V4.1 Flash Free**
   model.
2. Paste this link into the chat:

   ```
   https://github.com/Shubham-Valesha/jio-stb-clean-home
   ```
3. Let the agent run. It clones the repo, reads [`AGENTS.md`](AGENTS.md), and does
   every step itself. When it needs your hands, it will say so — one thing at a
   time.

You only do four things:

1. **Plug the LAN cable** into your PC and into the box's **LAN** port.
2. **Cold-boot the box** when asked — unplug the power, wait 5 seconds, plug it
   back in. (Twice, at two points.)
3. **Accept the ADB dialog** on the TV once — tick **Always allow**, press **Allow**.
4. **Move the cable back** to your router when the agent says the box is done.

That is it. Nothing to install yourself first. It works on **Linux**, **macOS**
and **Windows**, and every step is reversible.

> Prefer to run it by hand? Skip to [The 60-second version](#the-60-second-version)
> — the agent runs exactly those commands.

---

## The 60-second version

```bash
git clone https://github.com/Shubham-Valesha/jio-stb-clean-home
cd jio-stb-clean-home

# Plug the LAN cable: laptop <-> the box's LAN port
sudo bash scripts/stb.sh setup
sudo bash scripts/stb.sh start

# Power-cycle the box: unplug the power plug, wait 5 s, plug it back in
bash scripts/stb.sh unlock         # queues ADB, then asks you to cold-boot again
bash scripts/stb.sh clean 192.168.10.2:5555

# Move the cable back to your router, then:
sudo bash scripts/stb.sh cleanup
```

That is the whole thing. Everything below is detail, checkpoints, and what to do
when a step misbehaves.

On **macOS**, the commands are the same as Linux; the first `setup` uses Homebrew
and needs Homebrew installed — see [macOS](#macos).

On **Windows**, the same steps are `.\windows\stb.ps1 setup`, `start`, `unlock`,
`clean`, `cleanup` — see [Windows](#windows).

> `192.168.10.1` and `192.168.10.2` are **fixed lab addresses** used only on the
> direct cable. They never touch your router or your normal network.

---

## Contents

- [How to use this](#how-to-use-this)
- [The 60-second version](#the-60-second-version)
- [What this does](#what-this-does)
- [How the agent drives it](#how-the-agent-drives-it)
- [Is my box supported?](#is-my-box-supported)
- [What you need](#what-you-need)
  - [Windows](#windows)
  - [macOS](#macos)
- [Step by step](#step-by-step)
  - [1. Prepare the laptop](#step-1-prepare-the-laptop)
  - [2. Start the local server](#step-2-start-the-local-server)
  - [3. First cold boot](#step-3-first-cold-boot)
  - [4. Turn on ADB](#step-4-turn-on-adb)
  - [5. Clean the box](#step-5-clean-the-box)
  - [6. Restore the laptop](#step-6-restore-the-laptop)
  - [Router-level DNS block (optional)](#router-level-dns-block-optional)
- [Troubleshooting](#troubleshooting)
- [Undo everything](#undo-everything)
- [FAQ](#faq)
- [Safety and legal](#safety-and-legal)
- [How this was built](#how-this-was-built)
- [Credits](#credits)
- [License](#license)

---

## What this does

The box runs a TR-069 (CWMP) client. On boot it phones home to Jio's server and
asks what to do. We answer that call locally and tell it to switch on ADB. Then
we use ADB to clean it up.

| Removed / disabled for user 0 | Kept |
|---|---|
| Jio ads, promo content, analytics, telemetry and diagnostics | Netflix (`com.netflix.ninja`, `com.netflix.partnertoken`) |
| OTA/FOTA updaters, command-push and remote-diagnose apps | Hardware and TV services (`com.jio.stb.jioservice`, `com.jio.sdk`, Bluetooth, remote, TIF, DIAL) |
| The stock ad-filled Jio launcher and Jio Store | Stock Android TV Settings for Wi-Fi and Settings |
| Preinstalled OTT apps except Netflix (Prime Video, Hotstar, SonyLIV, Zee5, Sun NXT) | System overlays and `com.droidlogic.*` |

The stock launcher, Jio bloat and OTT apps are **uninstalled for the current
user**, not deleted from the system, and the Jio settings app is disabled for
user 0. Before touching anything, `clean` saves the stock launcher APK, disabled
packages, any existing CleanYourTV `config.json`/wallpapers and the Android
settings to `.state/backups/<unit>/` and writes a `rollback.ps1` and
`rollback.sh` for that box. The backup folder is named from the model and build,
never the serial number.

**What it does not do:** no root, no firmware, no bootloader, no DRM, no
subscription bypass. It changes settings on a device you own.

![Before and after](docs/img/before-after.png)

*Left: the stock Jio launcher and its promo carousel. Right: CleanYourTV after the cleanup.*

### How it works

```
   box  ──LAN cable──  laptop
    │                    │
    │   DHCP 192.168.10.2│  eth_server.py  (DHCP + DNS + captive portal)
    │   DNS acs.oss.jio.com → laptop
    │   HTTPS (pinned cert chain)
    └──────────────────► pass_front.py  ──►  GenieACS  ──►  task:
                                              USBDebugging = true
```

---

## How the agent drives it

Every new chat is treated as a **new device**: the agent starts from the top of
the loop, even if an earlier session finished on this laptop. If ADB is already
enabled on the box for that session, say **"ADB activated"** and the agent skips
setup, start and unlock and goes straight to the next step (`clean`, or `verify`
if the clean home is already applied).

Under the hood the agent loops on one command, `next`, which prints `KEY=value`
state plus a single `NEXT_ACTION`, a literal `NEXT_COMMAND`, and a
plain-language `NEXT_INSTRUCTION`. The agent does the action, re-runs `next`, and
repeats until `NEXT_ACTION=done`. `doctor` is the same check in prose, for you.

```bash
bash scripts/stb.sh next            # Linux / macOS: machine-readable state
bash scripts/stb.sh doctor          # Linux / macOS: the same thing, for a human
```

```powershell
.\windows\stb.ps1 next              # Windows: same keys, same actions
.\windows\stb.ps1 doctor            # Windows: the same thing, for a human
```

You do not need to understand the commands below to use the agent, but they are
the same commands it runs, so you can follow along or take over at any point.

---

## Is my box supported?

| Model | Android | Firmware tested | Clean home + ads off | Developer Options + ADB after a reboot |
|---|---|---|---|---|
| `JMSC200A` | 11 | `25.1.23` | ✅ | ✅ persists across reboots |
| `JMSD200A` | 11 | `25.1.9`  | ✅ | ✅ persists across reboots |
| `JMSK200A` | 11 | not tested | likely works | likely the same as `JMSC200A` |
| `JHSC200` (JHS / JioOS 2.0) | — | unlock tested | needs `start --jhs` (forged eMudhra chain, see [NOTICE.md](NOTICE.md)); keeps `com.jio.tr069client` so ADB `:5555` returns on cold boot | pending test |
| Other families | — | — | ❌ unsupported | different certificate chain |

Check yours before you start: **Settings → About**, or the label on the bottom.
The firmware string looks like `JioSTB-<MODEL>-<version>`.

The ad-free result is stored **on the box** and survives reboots. The unlock
step also enables Developer Options and ADB through Android's global settings
(`development_settings_enabled=1` and `adb_enabled=1`), so both persist across
reboots without the laptop — verified on both tested models.

> Tried it on another model? Please
> [open a model report](https://github.com/Shubham-Valesha/jio-stb-clean-home/issues/new?template=model-report.md)
> so the table grows.

---

## What you need

- [ ] A **Linux laptop** with NetworkManager (Arch, Debian/Ubuntu, Fedora, openSUSE),
      **a macOS laptop** with Homebrew, **or a Windows 10/11 laptop** with Docker Desktop.
- [ ] **Docker** — the setup script installs it if missing (Docker Desktop or,
      on macOS, colima).
- [ ] **Internet on the laptop** — Wi-Fi is easiest, because the cable is about to
      be used by the box. The script pulls the Docker images before switching the
      cable, so a wired-only laptop also works.
- [ ] One **Ethernet cable**.
- [ ] The box, its **12 V power adapter**, and its **remote**.
- [ ] ~15 minutes, and **two power cycles**.

### Before you start

```bash
nmcli device status      # Linux: note the "ethernet" device, e.g. enp2s0
networksetup -listallhardwareports   # macOS: note the Device, e.g. en5
docker compose version
adb version
bash scripts/stb.sh doctor   # optional: checks everything below for you
```

On Windows, the equivalent is:

```powershell
Get-NetAdapter            # note the wired adapter's Name
.\windows\stb.ps1 doctor
```

If something is missing, the setup script installs it (on Windows through
`winget`, on macOS through Homebrew).

> **Never run the setup with the cable plugged into your router.** It puts a
> static address on that port. The script only creates and edits its own profile,
> but the cable must go to the box.

### Windows

Yes — native Windows is supported. `windows\stb.ps1` is a PowerShell port of every
Linux script: same lab addresses, same task queue, same package list. You do not
need Git Bash or a live USB. (Docker Desktop, which the setup installs, uses
WSL 2 as its engine on Windows and turns it on for you.)

**What it needs:** Windows 10/11, Docker Desktop in **Linux container** mode, and
an Ethernet port (or a USB-to-Ethernet adapter). Python 3, `adb` and Docker
Desktop are installed with `winget` when they are missing (and `winget` is
available); otherwise the error names the package to install.

From PowerShell in the repo folder:

```powershell
.\windows\stb.ps1 setup     # asks for admin: tools, images, firewall, 192.168.10.1
.\windows\stb.ps1 start
.\windows\stb.ps1 unlock    # cold-boot the box when it asks
.\windows\stb.ps1 clean
.\windows\stb.ps1 cleanup   # asks for admin: DHCP and firewall restored
```

You can also double-click `windows\stb.cmd` for this help, or run
`windows\stb.cmd setup` from `cmd.exe`.

The Linux, macOS and Windows commands line up exactly:

| Step | Linux / macOS | Windows |
|---|---|---|
| Check everything | `bash scripts/stb.sh doctor` | `.\windows\stb.ps1 doctor` |
| Machine-readable state | `bash scripts/stb.sh next` | `.\windows\stb.ps1 next` |
| Prepare the laptop | `sudo bash scripts/stb.sh setup` | `.\windows\stb.ps1 setup` |
| Start the server | `sudo bash scripts/stb.sh start` | `.\windows\stb.ps1 start` |
| Turn on ADB | `bash scripts/stb.sh unlock` (queue, boot, then `--wait-only`) | `.\windows\stb.ps1 unlock` |
| Clean the box | `bash scripts/stb.sh clean 192.168.10.2:5555` | `.\windows\stb.ps1 clean` |
| Verify after reboot | `bash scripts/stb.sh verify 192.168.10.2:5555` | `.\windows\stb.ps1 verify` |
| Restore the box | `bash scripts/stb.sh restore 192.168.10.2:5555` | `.\windows\stb.ps1 restore` |
| Restore the laptop | `sudo bash scripts/stb.sh cleanup` | `.\windows\stb.ps1 cleanup` |

Things worth knowing:

- The first `setup` can take a few minutes. Docker Desktop is large and may ask
  you to enable WSL 2 or sign out once. Finish that, open Docker Desktop, then
  re-run `setup`. `doctor` tells you what is still missing.
- It sets `192.168.10.1/24` with `New-NetIPAddress` and opens **only the Ethernet
  adapter** in Windows Firewall. `cleanup` removes both and turns DHCP back on.
- It refuses to run if Docker Desktop is in Windows-container mode.
- WSL2 is not used for the helper: DHCP and DNS have to answer on the physical
  Ethernet port, so the helper runs as a normal Windows process.

> **The same warning applies:** plug the cable into the box, not into your
> router, before running `setup`.

### Testing the Windows port

Two checks need no box, no cable and no admin:

```powershell
.\windows\stb.ps1 doctor            # tools, Docker mode, network, firewall
python scripts\tests\acs-test.py    # the shared GenieACS queue logic
```

The second one starts a throwaway HTTP server and runs `scripts/acs.py`, the
same client the Unix scripts use. So the task queue has one implementation and
one test on every platform. It takes a few seconds and exits `0` on success.

CI runs the checks on a real `windows-latest` runner for every change under
`windows/`, plus the shared package/apps manifests, rollback template and ACS
test — see [`.github/workflows/windows.yml`](.github/workflows/windows.yml).

Running it on real hardware for the first time? Follow
[`windows/TESTING.md`](windows/TESTING.md) — a per-box test card with checkpoints
and the exact outputs to record.

What still needs real hardware: DHCP/DNS answering on the physical Ethernet
port, the box checking in, and ADB over the cable. A Windows laptop, or a
Windows VM with a USB-to-Ethernet adapter passed through, is the only way to
exercise those.

### macOS

Yes — macOS is supported natively through the same `scripts/stb.sh` interface.
The shell scripts are shared; only the laptop-side plumbing differs:
`networksetup` replaces NetworkManager, the application firewall replaces ufw,
and Docker Desktop (or colima) replaces a systemd service.

**What it needs:** macOS with a [Homebrew](https://brew.sh) that still supports
your release (typically the last three major versions; `setup` prints the
one-line installer if it is missing), an
Ethernet port or USB-to-Ethernet adapter. `setup` installs `docker`,
`docker-compose`, `android-platform-tools` and `python` through Homebrew, creates
a small Python venv under `.state/` for `pycryptodome` (Homebrew Python is
externally managed), and starts Docker Desktop or colima. **Do not run Homebrew
as root**; the script drops back to your user automatically.

From the repo folder:

```bash
sudo bash scripts/stb.sh setup      # tools, images, firewall, 192.168.10.1
sudo bash scripts/stb.sh start
bash scripts/stb.sh unlock          # cold-boot the box when it asks
bash scripts/stb.sh clean
sudo bash scripts/stb.sh cleanup    # DHCP and firewall restored
```

Things worth knowing:

- `setup` needs `sudo`. It finds the cable's service with
  `networksetup -listnetworkserviceorder`, saves the current DHCP/manual
  configuration, DNS servers and IPv6 mode, then sets `192.168.10.1/24` with no
  router and no DNS, so the port never becomes your internet. `cleanup` puts the
  saved configuration back.
- If the macOS firewall is on, `setup` allows incoming connections for the
  `python3` that runs the DHCP/DNS/TLS helper, and `cleanup` removes that entry.
  If you see the "Do you want the application python3 to accept incoming
  network connections?" dialog, click **Allow**.
- macOS Internet Sharing (`bootpd`) also answers DHCP. Turn it off in
  **System Settings → General → Sharing** before `start`; `doctor` and `start`
  warn if it is running.
- The Docker engine must be running. `setup` starts Docker Desktop if it is
  installed, otherwise it uses colima; `docker info` is the check `doctor` uses.
- On Apple Silicon the GenieACS image is amd64-only. The compose file pins that
  platform: Docker Desktop runs it through Rosetta (Settings → General → *Use
  Rosetta for x86_64/amd64 emulation*), and `setup` enables amd64 emulation
  inside colima before pulling. If the `genieacs` container will not start,
  install Docker Desktop or run `colima start --arch x86_64`.
- The lab link and every step after `start` are identical to Linux: the box gets
  `192.168.10.2`, the helper answers DHCP/DNS on the cable, and ADB comes up the
  same way.

Two checks need no box, no cable and no admin:

```bash
bash scripts/stb.sh doctor              # tools, cable service, firewall, Docker
bash scripts/tests/macos-net-test.sh    # the networksetup parsers, with stubs
```

CI runs those plus Bash 3.2 syntax and the entry points on a real `macos-latest`
runner — see [`.github/workflows/unix.yml`](.github/workflows/unix.yml).

What still needs real hardware: the same four physical bits as Windows — DHCP/DNS
answering on the cable, the box checking in, the TLS front-end being accepted, and
ADB over the cable.

---

## Step by step

Each step has a **checkpoint**. Do not move on until it passes.

> The commands below are the Linux ones, and macOS uses the same `scripts/stb.sh`
> commands (with `sudo` on `setup`, `start`, `stop` and `cleanup`). On Windows,
> every step is the same but the command is `.\windows\stb.ps1 <action>` — see the
> table in [Windows](#windows).

### Step 1: Prepare the laptop

Plug the cable into the laptop and into the **LAN** port on the box, then:

```bash
sudo bash scripts/stb.sh setup
```

It will:

1. find the wired interface,
2. install `docker`, `adb`, `curl`, `python-pycryptodome` if missing,
3. pull the local-server images (needs internet — done before the switch),
4. open the firewall on that interface only,
5. create a NetworkManager profile `jio-stb-direct` with `192.168.10.1/24`,
6. activate it.

**Checkpoint:** the last line says `<iface> is now 192.168.10.1/24`.

<details>
<summary>If it fails</summary>

| Message | Fix |
|---|---|
| `No wired Ethernet interface found` | plug the cable in, or run `IFACE=enp3s0 sudo bash scripts/stb.sh setup` |
| dies at `docker compose pull` | no internet; connect Wi-Fi and re-run |
| `Could not put 192.168.10.1 on ...` | cable not in the box, or the profile did not come up: `sudo nmcli connection up jio-stb-direct` |

</details>

---

### Step 2: Start the local server

```bash
sudo bash scripts/stb.sh start
```

This starts GenieACS + MongoDB in Docker, then the DHCP/DNS helper, which starts
the TLS front-end.

**Checkpoint:** you see `GenieACS NBI/CWMP RUNNING`, `DHCP on 67`,
`DNS on 192.168.10.1:53`, and `pass_front.py` on `8443`.

<details>
<summary>Check it manually</summary>

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:7557/devices/   # 200
ss -lun | grep ':67 '                                                    # DHCP
ss -ltn | grep ':8443'                                                   # TLS
```

GenieACS web UI: <http://127.0.0.1:3000> (`admin` / `admin`).

</details>

---

### Step 3: First cold boot

Unplug the **power plug** from the box. Wait 5 seconds. Plug it back in.

Standby on the remote is not enough — the box only checks in at boot.

Watch the log:

```bash
tail -f "vendor/STB-Comprehensive-Guide/Enable DeveloperOptions/eth_server.log"
```

**Checkpoint:** within about a minute you see:

```
[+] Received DHCP Discover ...
[✓] STB successfully assigned IP 192.168.10.2 ...
[+] Answered HTTP 204 (Connectivity Check) for 192.168.10.2
[+] Resolved DNS for 'acs.oss.jio.com' ... -> 192.168.10.1
```

And the box appears in the server:

```bash
curl -s http://127.0.0.1:7557/devices/ | python3 -m json.tool
```

<details>
<summary>If no DHCP line appears</summary>

- Cable in the box's **LAN** port, not a WAN/ONT port.
- You power-cycled by the plug, not the remote.
- The lab address is missing: `ip -4 addr show <iface> | grep 192.168.10.1`.
- Try another cable or port.

If DHCP works but there is no `Inform` in
`vendor/STB-Comprehensive-Guide/Enable DeveloperOptions/tls/pass_front.log`,
the firewall is the usual cause: `sudo ufw status`.

</details>

---

### Step 4: Turn on ADB

```bash
bash scripts/stb.sh unlock
```

It clears the task queue, queues **one** task (`USBDebugging=true`), restarts the
server, then asks you to **power-cycle the box again**. Do that.

Once ADB connects, it also stores `development_settings_enabled=1` and
`adb_enabled=1` on the box, so Developer Options and ADB survive reboots without
the laptop.

**Checkpoint:** it prints `ADB connected: <MODEL> (<FIRMWARE>)` and
`Developer Options + ADB enabled and set to survive reboots`.

If the TV shows **"Allow USB debugging?"**, tick **Always allow** and press
**Allow** with the remote.

<details>
<summary>Why this step is fussy</summary>

- The box only checks in at boot. Its remote-wake port is closed and its periodic
  interval is 24 h, so a power cycle is the only trigger.
- `JMSD200A` rejects some update parameters with `9007 Invalid parameter value`
  and then stalls the whole queue. The script queues **only** the ADB task.
- GenieACS caches the queue at startup, so the script restarts the container after
  queueing.

If it still does not open: confirm the task list is empty afterwards (it was
delivered), look for `USBDebugging` in `tls/pass_front.log`, and power-cycle once
more. Do not add extra parameters.

</details>

<details>
<summary>Manual fallback</summary>

```bash
# find the device id
curl -s http://127.0.0.1:7557/devices/ | python3 -m json.tool

# queue only the ADB task
curl -s -X POST "http://127.0.0.1:7557/devices/<DEVICE_ID>/tasks" \
  -H 'Content-Type: application/json' \
  -d '{"name":"setParameterValues","parameterValues":[["Device.JioSTB.USB.USBDebugging",true,"xsd:boolean"]]}'

docker restart genieacs
# power-cycle the box, then
adb connect 192.168.10.2:5555
```

</details>

---

### Step 5: Clean the box

```bash
bash scripts/stb.sh clean 192.168.10.2:5555
```

`clean` runs the whole streamlined setup in order:

1. **Backup first** into `.state/backups/<model>-<build>/`: the stock launcher
   APK(s), `disabled_packages.txt`, any existing CleanYourTV `config.json` and
   wallpapers, and the Android settings `clean` is about to change. It also
   generates `rollback.ps1` and `rollback.sh` for that unit. If that folder
   already holds a backup but the box is still stock (CleanYourTV is not
   installed), it is a different unit with the same model/build: the old backup
   is archived as `.state/backups/<unit>-<timestamp>/` and a fresh backup is
   taken for this box. An already-cleaned box reuses its own backup.
2. **CleanYourTV v3.6.0** (`versionCode 15`, HOME `priority="1000"`): install,
   push `config.json` (`{"app_library": true, "tile_menu": true}`) through
   ThemeProvider, grant location + `WRITE_SECURE_SETTINGS`, allow
   `AUTO_START`/`APP_AUTO_START` + `appops write-settings`, register
   `GuardRevival` as a notification listener, set
   `user_setup_complete=1`/`tv_user_setup_complete=1`, lock
   `com.gathin.tvhome/.MainActivity` as permanent Home, and bind
   `HomeKeyService` + `InputKeyService`.
3. **Uninstall for user 0** every package in the `core` and `ott` groups of
   [`packages.txt`](packages.txt) with `pm uninstall --user 0` (Netflix and the
   kept services are never touched).
4. **Disable** the `disable` group (`com.rjil.jiostbsetting`) with
   `pm disable-user --user 0`, so Wi-Fi and Settings open stock Android TV
   Settings.
5. **Lockdown flags**: `ota_disable_automatic_update=1`, `adb_enabled=1`,
   `development_settings_enabled=1`; AdGuard Private DNS
   (`private_dns_mode=hostname`, `private_dns_specifier=dns.adguard-dns.com`);
   inactivity sleep off (`screen_off_timeout=2147483647`,
   `stay_on_while_plugged_in=7`, `sleep_timeout=-1`,
   `screensaver_activate_on_sleep=0`).
6. **Optional apps** from [`apps.txt`](apps.txt): Cx File Explorer 2.4.0, Jio
   Installer 1.0.0, NetMirrorTV and TizenTube Cobalt 2.0.3. The APKs are not
   committed; put them in `vendor/apps/` (git-ignored) or pass `--apps-dir DIR`
   / `-AppsDir DIR`. Missing APKs are skipped with a warning. Jio Installer may
   show a one-time **ALLOW** prompt on the TV when it installs an APK.
7. **Reboot once** and wait for ADB, then run `verify`: Home key,
   `HomeKeyService`/`InputKeyService` with `Crashed services: []`, GuardRevival,
   permissions, config, Wi-Fi SSID (hidden in output), clock/date, stock
   Settings pills, Tile Menu, AdGuard DNS/ad-blocking, sleep-off flags and kept
   services. The report is written to `.state/backups/<unit>/verify.txt` with
   screenshots in `screenshots/`.

On Windows the same flow is `.\windows\stb.ps1 clean` (use `-NoReboot` to skip
the reboot and run `verify` later, `-ForceBackup` to refresh the backup, and
`-Unit`/`-AppsDir` to override the folder names).

**Checkpoint:** the box lands on CleanYourTV after the reboot and `verify`
reports `0 fail`.

![The clean home screen](docs/img/clean-home.png)

*CleanYourTV as the home screen.*

<details>
<summary>What exactly gets removed, disabled and kept</summary>

`packages.txt` is the single source; the groups are:

**`core` — uninstalled for user 0 (52 packages; JHS-series boxes keep `com.jio.tr069client`)**

```
com.iwedia.ui.rjio.launcher.reliance
com.iwedia.httpupdate
com.iwedia.updateservice
com.iwedia.pvodupdateservice
com.iwedia.updatercuotaservice
com.jio.media.stb.ondemand.patchwall
com.jio.tr069client
com.jio.httpupdate
com.jio.usbupdate
com.jio.fota
com.jio.store
com.rjil.jio.stb.commandreceiver
com.jio.adc.aka
com.jio.adc.embedded
com.jio.backgroundscheduler
com.jio.jiobackgroundscheduler
com.jio.stb.rcuupdate
com.aksys.jiogamepad
com.jio.stbwidget
com.jio.stb.bot
com.jio.stbadservice
com.jio.systemstats
com.rjil.podlogservice
com.rjil.jiostblogservice
com.jio.stb.remotediagnose
com.jio.bioscopecontentservice
com.jio.appoptimizer
com.jio.smartmemorymanager
com.jio.jiopay
com.jiostb.jiogames
com.jio.screensaver
com.jio.stb.screensaver
com.jio.universalsetup
com.omni.simplesetup
com.omni.sci
com.jio.web
com.jio.yt
com.android.app.jio.voiceassist
com.jio.myhome.mediasharedmp
com.jiostb.fti
com.jiostb.inactivitytimer
com.jio.jiocloudpc
com.jio.stb.catv
com.media.jio.sso.stb
com.inn.nvengineer
com.jio.jiocall
com.jio.product.exploremyremote
com.omni.touchclient
com.teamviewer.quicksupport.addon.jio
com.jio.jslgw
com.jio.jiosmartsecurityserver
com.jio.stb.hotellauncher
```

**`ott` — preinstalled OTT apps uninstalled for user 0 (14 packages; Netflix is kept)**

```
com.amazon.amazonvideo.livingroom
in.startv.hotstar
com.jiotv.sonyliv
com.zee5.aosp
com.suntv.sunnxt
com.jio.media.jiotvplus
com.jio.media.jiobeats
com.jio.media.livetv
com.jio.myjiotv
com.discoveryplus.tv.jiotv
com.etvwin.androidtv
com.hoichoi.mitv
com.jio.media.jionewsstb
com.jio.mymusic.app
```

**`disable` — disabled for user 0, not uninstalled**

```
com.rjil.jiostbsetting
```

**`keep` — never removed (hardware/TV services, remote control centre and Netflix)**

```
com.jio.stb.jioservice
com.jio.sdk
com.iwedia.bluetoothconnectionservice
com.jio.remote.btserver
com.rjl.mobileremote.receiver
com.jio.stb.tifextn
com.jio.dialserver
com.jio.controlcentre
com.netflix.ninja
com.netflix.partnertoken
```

System overlays and `com.droidlogic.*` are not in any removal group and stay
installed. The stock launcher and Jio settings app carry stable roles in
`packages.txt` so `restore`/rollback know which app to put back and which one
was disabled.

</details>

<details>
<summary>Verify by hand</summary>

```bash
T=192.168.10.2:5555
bash scripts/stb.sh verify "$T"     # report + screenshots

adb -s $T shell 'cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME'
# must be com.gathin.tvhome/.MainActivity

adb -s $T shell 'settings get global ota_disable_automatic_update'   # 1
adb -s $T shell 'settings get global adb_enabled'                    # 1
adb -s $T shell 'settings get global private_dns_mode'               # hostname
adb -s $T shell 'settings get global private_dns_specifier'          # dns.adguard-dns.com
adb -s $T shell 'settings get system screen_off_timeout'             # 2147483647
adb -s $T shell 'settings get global stay_on_while_plugged_in'       # 7
adb -s $T shell 'settings get secure sleep_timeout'                  # -1
adb -s $T shell 'settings get secure screensaver_activate_on_sleep'  # 0
```

</details>

---

### Step 6: Restore the laptop

Move the cable from the laptop to your **router** (the box end stays), then:

```bash
sudo bash scripts/stb.sh cleanup
```

It stops the server, removes the firewall rule, deletes `jio-stb-direct` (Linux)
or restores the saved macOS service configuration, and re-activates whatever wired
profile was active before.

**Checkpoint:** your laptop's wired networking is back to normal, and the box has
internet again.

---

### Router-level DNS block (optional)

The box is already protected by `clean` (OTA frozen, OTA/FOTA packages removed,
AdGuard Private DNS). For extra hardening you can also stop it reaching Jio's
management and telemetry servers at your router, **before** moving the cable
back to the router. Sinkhole these domains to `0.0.0.0` / NXDOMAIN in your
router's DNS blocker (OpenWrt `dnsmasq`, AdGuard Home, Pi-hole, ...):

- `acs.oss.jio.com` - TR-069 ACS (remote management)
- `tr069.jio.com` - TR-069
- `jiodeviceheartbeat-v4.jio.com` - heartbeat
- `jiodeviceheartbeat-v6.jio.com` - heartbeat

OpenWrt `dnsmasq` example (`/etc/config/dhcp`, or LuCI -> Network -> DHCP and
DNS -> Addresses):

```
address=/acs.oss.jio.com/0.0.0.0
address=/tr069.jio.com/0.0.0.0
address=/jiodeviceheartbeat-v4.jio.com/0.0.0.0
address=/jiodeviceheartbeat-v6.jio.com/0.0.0.0
```

AdGuard Home / Pi-hole: add the four domains as exact block rules (or Local DNS
records pointing to `0.0.0.0`). Then cold-reboot the box (unplug power, wait 5 s,
plug it back in) so its in-memory DNS cache is cleared.

**Private DNS caveat:** `clean` sets AdGuard Private DNS on the box
(`private_dns_mode=hostname`, `dns.adguard-dns.com`). Android Private DNS uses
DNS-over-TLS (port 853) straight to AdGuard, so it **bypasses router DNS** and
the router sinkhole has no effect while it is on. To make the router block
effective, either set the box's Private DNS to **Automatic**/**Off** (it then
uses the router's DNS) or block outbound DoT (TCP/UDP 853) on the router.

Do not add this block while the laptop is still unlocking/cleaning the box: the
local lab helper answers `acs.oss.jio.com` itself. On JHS-series boxes keep the
TR-069 client installed (ADB depends on it); the DNS block does not remove the
app, it only stops it reaching Jio.

---

## Troubleshooting

Run this first — it checks the whole chain and tells you the next command:

```bash
bash scripts/stb.sh doctor      # Linux / macOS
```

```powershell
.\windows\stb.ps1 doctor        # Windows
```

| Symptom | Cause | Fix |
|---|---|---|
| `No wired Ethernet interface found` | no cable/adapter | plug in, or set `IFACE=` |
| `No wired Ethernet adapter found` | no cable/adapter (Windows) | plug in, or pass `-InterfaceAlias "Ethernet"` |
| setup dies at `docker compose pull` | no internet | connect Wi-Fi, re-run |
| `does not have 192.168.10.1/24` | profile not active | `sudo nmcli connection up jio-stb-direct` (Linux) / re-run `setup` (macOS) |
| `Homebrew is required` (macOS) | Homebrew not installed | run the one-line installer printed by `setup`, then re-run it |
| `Could not find the macOS network service` | adapter disabled or renamed | enable it in System Settings → Network, or pass `IFACE=enX` |
| `Docker is installed but its engine is not running` (macOS) | daemon stopped | open Docker Desktop, or run `colima start`, then re-run `setup` |
| `Docker Desktop is not running` (Windows) | Docker not started | open Docker Desktop; finish WSL 2 setup if asked |
| `Docker Desktop is using Windows containers` | wrong container mode | right-click the tray icon → *Switch to Linux containers* |
| `UDP 67 is held by ...` / no DHCP lines | Internet Sharing (`bootpd`) on macOS, or ICS on Windows | turn Internet Sharing off; stop Internet Connection Sharing or disable it for that adapter |
| no DHCP lines after boot | wrong port, or not power-cycled by the plug | check LAN port, unplug 5 s |
| DHCP but no DNS | firewall | `sudo ufw status` (Linux), or allow `python3` incoming connections (macOS), re-run setup |
| DNS but no `Inform` | box cached the old server, or TLS rejected | power-cycle again; check the log for certificate errors |
| `python3 wants to accept incoming connections` (macOS) | application firewall prompt | click **Allow**; `cleanup` removes the entry afterwards |
| `unlock-adb.sh` says no box checked in | the box never Informed | boot it while the server is running |
| ADB port is open but no device is attached | this PC has no adb transport, so the TV dialog cannot appear | `bash scripts/stb.sh unlock --wait-only` (Windows: `.\windows\stb.ps1 unlock -WaitOnly`) |
| ADB port never opens | task missed the boot | re-run `unlock-adb.sh`, power-cycle |
| Developer Options or ADB off after reboot | settings were not stored | re-run `unlock` (or `clean`); it sets `development_settings_enabled` and `adb_enabled` to `1` |
| `adb` says `unauthorized` | dialog not accepted | wake the TV, accept "Always allow" |
| `adb` says `offline` | stale transport | `adb kill-server && adb connect 192.168.10.2:5555` |
| `more than one device` | old Wi-Fi transport listed | `adb disconnect <old-ip>:5555` |
| home unchanged after cleanup | stock launcher still default | re-run `install-launcher.sh`, reboot |
| ads return after an update | OTA installed | re-run `bash scripts/stb.sh clean 192.168.10.2:5555` |
| box not found over mDNS later | different network | `adb connect <box-ip>:5555` |

### Read the two logs

```bash
G="vendor/STB-Comprehensive-Guide/Enable DeveloperOptions"

tail -f "$G/eth_server.log"      # DHCP / DNS / captive portal
tail -f "$G/tls/pass_front.log"  # what the box sent and received
```

A healthy boot, in order: `DHCP Discover → Offer 192.168.10.2 → ACK`, then
`HTTP 204`, then `DNS acs.oss.jio.com → 192.168.10.1`, then a TLS connect and
`POST /ftacs-digest/ACS`.

On Windows:

```powershell
$G = "vendor\STB-Comprehensive-Guide\Enable DeveloperOptions"
Get-Content "$G\eth_server.log" -Tail 40 -Wait
Get-Content "$G\tls\pass_front.log" -Tail 40 -Wait
```

A `9007 Invalid parameter value` fault means a bad parameter was queued. Clear
the tasks and queue only `USBDebugging` (`unlock-adb.sh` does this).

### Start over

```bash
sudo bash scripts/stb.sh cleanup
# replug the cable into the box, then
sudo bash scripts/stb.sh setup
sudo bash scripts/stb.sh start
bash scripts/stb.sh unlock
```

On Windows:

```powershell
.\windows\stb.ps1 cleanup
# replug the cable into the box, then
.\windows\stb.ps1 setup
.\windows\stb.ps1 start
.\windows\stb.ps1 unlock
```

Re-running is safe. A failed attempt does not damage the box.

---

## Undo everything

### Restore the stock launcher and re-enable everything

```bash
bash scripts/stb.sh restore 192.168.10.2:5555
```

```powershell
.\windows\stb.ps1 restore
```

That runs the per-unit rollback generated by `clean`
(`.state/backups/<unit>/rollback.ps1` on Windows,
`.state/backups/<unit>/rollback.sh` on Linux/macOS): it reinstalls the stock
launcher APK from the backup if needed, reinstalls and re-enables every package
in `core`, `ott` and `disable`, restores the CleanYourTV `config.json` and
wallpapers saved before clean, and puts the captured Android settings back
(OTA, Private DNS, sleep, accessibility, screensaver, setup flags). Optional
apps installed by `clean` are removed unless you pass `-KeepApps` /
`--keep-apps`. If no backup exists, `restore` falls back to reinstalling the
manifest packages and clearing the clean settings. CleanYourTV stays installed;
remove it with:

```bash
adb -s 192.168.10.2:5555 uninstall com.gathin.tvhome
```

`restore` leaves Developer Options and ADB enabled. To turn them off too, run:

```bash
adb -s 192.168.10.2:5555 shell 'settings put global adb_enabled 0; settings put global development_settings_enabled 0'
```

### Undo one package

```bash
adb -s 192.168.10.2:5555 shell cmd package install-existing --user 0 com.jio.store
```

### Factory reset

Wipes `/data`: the clean home, the disabled packages and ADB all go away, along
with app logins. Re-run the procedure afterwards.

### What is never changed

Firmware, bootloader, the system partition, your Wi-Fi credentials on the box,
your streaming-app accounts.

---

## FAQ

<details>
<summary><b>How do I use this? Do I install anything first?</b></summary>

Nothing first. Open [opencode](https://opencode.ai) with the **DeepSeek V4.1
Flash Free** model and paste the repo link into the chat. The agent clones the
repo and installs whatever it needs (Docker, Python, `adb`) as part of `setup`.
You only plug the cable, cold-boot the box twice, accept one dialog on the TV,
and move the cable back. See [How to use this](#how-to-use-this).

</details>

<details>
<summary><b>Will Netflix still work? What happens to the other streaming apps?</b></summary>

Netflix (`com.netflix.ninja` and `com.netflix.partnertoken`) is kept and still
works. JioTV+, Prime Video, Hotstar, SonyLIV, Zee5 and Sun NXT are uninstalled
for user 0, so they disappear from the launcher; `restore` (or `cmd package
install-existing --user 0 <package>`) brings any of them back. Jio's ad,
analytics, telemetry, diagnostics and update services are removed as well.

</details>

<details>
<summary><b>Does this root the box?</b></summary>

No. Everything runs over ADB as the `shell` user. No `su`, no firmware changes.

</details>

<details>
<summary><b>Does it survive a reboot?</b></summary>

Yes. The launcher and the disabled packages are stored on the box and have been
verified across reboots on both tested models. The unlock step also enables
Developer Options and ADB persistently (`development_settings_enabled=1` and
`adb_enabled=1`), so both stay on after a reboot without the local server.

</details>

<details>
<summary><b>Do I need the laptop after setup?</b></summary>

No. The clean home, disabled packages, Developer Options and ADB all stay on
the box. Plug the laptop in again only if you want to change something with
ADB.

</details>

<details>
<summary><b>Can I install new apps?</b></summary>

Yes. Jio Store is removed by the cleanup, so `clean` optionally installs the
apps listed in [`apps.txt`](apps.txt) when their APKs are present in
`vendor/apps/` (git-ignored) or a folder passed with `--apps-dir` / `-AppsDir`:
Cx File Explorer 2.4.0, Jio Installer 1.0.0, NetMirrorTV and TizenTube Cobalt
2.0.3. Missing APKs are skipped with a warning. Jio Installer may ask for a
one-time **ALLOW** prompt on the TV the first time it installs an APK.

</details>

<details>
<summary><b>Can I sideload my own APKs?</b></summary>

Yes — over ADB. The cleanup installs the new launcher with `adb install`, so any
APK installs the same way. ADB stays on across reboots; on your home network,
connect to the box's LAN address on port 5555, then:

```bash
adb -s <box-ip>:5555 install -r your-app.apk
```

`adb install` works whether or not "install unknown apps" is enabled, because it
is a shell-user install. On the box itself there is no Play Store; the optional
Cx File Explorer or Jio Installer apps can install APKs from a USB drive once
their storage/install permissions are granted.

</details>

<details>
<summary><b>Will an OTA update bring the ads back?</b></summary>

The updaters are disabled and automatic updates are frozen. If one slips
through, re-run `bash scripts/stb.sh clean 192.168.10.2:5555` (Linux) or `.\windows\stb.ps1 clean`
(Windows).

</details>

<details>
<summary><b>Why two cold boots?</b></summary>

The first boot makes the box check in, so the server can see it and queue a task.
The second boot delivers that task. There is no way to poke the box remotely.

</details>

<details>
<summary><b>Why a cable? Can it be done over Wi-Fi?</b></summary>

The first unlock needs the box to talk to *our* server instead of Jio's, which
means controlling DHCP and DNS on the network it boots onto. Afterwards, ADB over
Wi-Fi works normally.

</details>

<details>
<summary><b>Does it work on a Windows laptop?</b></summary>

Yes. `windows\stb.ps1` is a full PowerShell port, not a Git Bash wrapper. It
needs Docker Desktop in Linux-container mode, sets `192.168.10.1/24` with
`New-NetIPAddress`, and opens only the Ethernet adapter in Windows Firewall.
`cleanup` turns DHCP back on and removes the rule. `setup` can install Python,
`adb` and Docker Desktop through `winget`.

</details>

<details>
<summary><b>Does it work on a Mac?</b></summary>

Yes. The same `scripts/stb.sh` steps run on macOS; `setup` uses Homebrew,
`networksetup` and the application firewall instead of NetworkManager and ufw,
and starts Docker Desktop or colima. See [macOS](#macos). The only requirement is
Homebrew, because Docker, `adb` and Python come from it.

</details>

<details>
<summary><b>Can I use a Raspberry Pi instead of a laptop?</b></summary>

Yes, if it runs Docker and can do the DHCP/DNS/TLS part. The scripts assume
NetworkManager for the wired interface; you would set `192.168.10.1/24` manually.

</details>

<details>
<summary><b>Is this legal? Will Jio know?</b></summary>

It is your device. You are changing settings, not breaking DRM or redistributing
firmware. The box stops sending telemetry — that is the point. Nothing here hides
the device from Jio's network or bypasses a subscription. Local rules vary; this
is not legal advice.

</details>

<details>
<summary><b>I broke something.</b></summary>

Run `bash scripts/stb.sh restore 192.168.10.2:5555` (Linux) or
`.\windows\stb.ps1 restore` (Windows). If ADB is gone, do a factory reset
and start over. Nothing here is permanent.

</details>

---

## Safety and legal

This is an unofficial tool. It does not modify firmware, but it does disable
services the vendor ships. You are responsible for your device, your warranty,
and your local rules.

Nothing here is affiliated with or endorsed by Reliance Jio. Jio, JioFiber,
JioTV+, JioHotstar and related marks belong to Reliance Industries Limited. All
other app names belong to their owners.

**Never publish** your serial number, MAC address, device ID, Wi-Fi password, or
LAN addresses when asking for help. The model and firmware string are enough.

---

## How this was built

Written and tested in [opencode](https://opencode.ai) with a free model
(DeepSeek V4.1 Flash Free at the time of writing), on two real boxes. A human did
the cable swaps and verified every step; the agent wrote the scripts and the docs.
The `AGENTS.md` in this repo is the same playbook, so an agent on the free tier
can walk you through the procedure.

The Windows port (`windows/stb.ps1`) is a PowerShell translation of the same
procedure: same lab addresses, same one-task rule, same package list. It is
newer than the Linux scripts, so if a Windows-specific step misbehaves,
`.\windows\stb.ps1 doctor` names the broken link in the chain.

Two manifests are shared so the ports cannot drift: `packages.txt` is the only
place the removed/disabled/kept packages are listed (with stable roles for the
stock launcher and Jio settings app), and `apps.txt` describes the optional
APKs, their versions and permissions. `scripts/acs.py` is the only GenieACS task
client (both platforms call it). `scripts/check-docs.py` fails CI if a script or
one of the docs starts carrying its own copy or if either manifest is malformed.
The per-unit backup and generated rollback scripts live outside git in
`.state/backups/<unit>/`, so nothing personal is ever committed.

The macOS port keeps the same Bash entry point and swaps only the laptop side:
Homebrew for packages, `networksetup` for the cable, `socketfilterfw` for the
firewall, Docker Desktop/colima for the engine, and a `.state/venv` so
`pycryptodome` works with Homebrew's PEP 668 Python. `bash scripts/stb.sh doctor`
names a missing link the same way.

### Let opencode drive it

You do not even need to clone it yourself. Open
[opencode](https://opencode.ai), pick any model — including the free
**DeepSeek V4.1 Flash Free** — and paste the repo link:

> https://github.com/Shubham-Valesha/jio-stb-clean-home

The agent clones the repo, reads `AGENTS.md`, and runs the whole procedure. You
still do the physical bits: plugging the cable, power-cycling the box, and
accepting the dialog on the TV.

Every new chat is a fresh start for a new box. If ADB is already activated on the
box, mention **"ADB activated"** in your first message and the agent will skip
setup, start and unlock and go straight to the next step (`clean`).

If you already have the repo open in opencode, the bundled command does the same:

```
/setup-stb
```

---

## Credits

Built on the excellent [STB-Comprehensive-Guide](https://github.com/ramneet4002/STB-Comprehensive-Guide)
(MIT) by Romy, which packages the JFC-Group/Housekeeping-PoC work by ak_0o7 and
Otus9051. The clean launcher is **CleanYourTV** by gathin. The local server is
[GenieACS](https://genieacs.com/). See [NOTICE.md](NOTICE.md).

## License

MIT — see [LICENSE](LICENSE).

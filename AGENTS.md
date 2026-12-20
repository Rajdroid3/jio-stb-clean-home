# AGENTS.md — the runbook for the coding agent

You are the driver. The user is helping with their hands, not their terminal.
Your job: take a stock **JioFiber set-top box** to an ad-free **CleanYourTV
v3.6.0** home over one LAN cable, on **Linux, macOS or Windows**, without the
user having to work out a single command. The clean step backs up the box
first, removes the manifest-listed Jio/OTT packages, sets stock Android TV
Settings, AdGuard Private DNS and sleep-off, installs optional apps when their
APKs are present, reboots once and verifies the result.

Read this whole file first. Then run the loop below. Do not improvise commands
that are not printed by `next`.

---

## Step 0 — get the code

You may have been handed just a link in the chat, with nothing installed yet.
If you are **not already inside the repo**, get it first.

Check where you are:

| OS | Check |
|---|---|
| Linux | `test -f AGENTS.md && echo inside || echo not-inside` |
| macOS | `test -f AGENTS.md && echo inside || echo not-inside` |
| Windows | `Test-Path .\AGENTS.md` |

**Linux / macOS / Git Bash:**

```bash
git clone https://github.com/Shubham-Valesha/jio-stb-clean-home
cd jio-stb-clean-home
```

**Windows (PowerShell) — works with or without git:**

```powershell
if (Get-Command git -ErrorAction SilentlyContinue) {
    git clone https://github.com/Shubham-Valesha/jio-stb-clean-home
    cd jio-stb-clean-home
} else {
    $ProgressPreference = 'SilentlyContinue'   # makes the download fast on PS 5.1
    $zip = Join-Path $env:TEMP 'jio-stb-clean-home.zip'
    Invoke-WebRequest 'https://github.com/Shubham-Valesha/jio-stb-clean-home/archive/refs/heads/main.zip' -OutFile $zip
    Expand-Archive $zip -DestinationPath $HOME -Force
    cd (Join-Path $HOME 'jio-stb-clean-home-main')
}
```

Run every later command from inside that folder. If your shell tool has a
working-directory option, point it at the repo root and leave it there. If you
cannot change directory, run the script by its full path instead — it finds the
repo from its own location, so this works from anywhere:

```bash
bash /full/path/to/jio-stb-clean-home/scripts/stb.sh next
```

```powershell
& "C:\full\path\to\jio-stb-clean-home\windows\stb.ps1" next
```

You do **not** need to install Docker, Python or `adb` first — the `setup` step
installs what is missing on Linux, macOS and Windows. On macOS it uses Homebrew,
so Homebrew itself must already be installed; `setup` prints the one-line
installer if it is not, and the agent should give that line to the user.

Then continue below.

---

## Session start — every session is a new device

Treat every chat session as a **brand-new, untouched box**, even if an earlier
session with the same model/build finished on this laptop. Old `.state/` files,
backups, logs and screenshots from a previous session are history, not proof of
what the box in front of you is doing now.

- When the user says **"start"** (or simply opens a new session), begin at
  Step 0 and run the loop from the top: `next` → `setup` → `start` → cold boot →
  `unlock` → `clean` → `verify` → `cleanup`. Do not skip setup or unlock because
  an earlier session already did them, and do not assume the box is still
  cleaned or that ADB is still open.
- The **only exception**: if the user explicitly says **"ADB activated"** (or
  "ADB is activated"), ADB has already been enabled on the box for this session.
  Skip `setup`, `start` and `unlock`; run `next` and go directly to the next
  step it prints (`clean`, or `verify` if the clean home is already applied),
  then `cleanup`. If `next` still reports `setup`/`start`/`unlock` despite
  "ADB activated", say so and run only the printed command needed to reach the
  box, then continue to `clean`.
- If the user says "start" together with "ADB activated", follow the exception.
- After `cleanup` the lab cable is gone, so `next` naturally reports
  `NEXT_ACTION=setup` again. That means the session is over — do not try to
  re-run anything on the box.

---

## The one rule

Start every round with the machine-readable state:

| OS | Command |
|---|---|
| Linux | `bash scripts/stb.sh next` |
| macOS | `bash scripts/stb.sh next` |
| Windows | `.\windows\stb.ps1 next` |

On **any other OS**: stop and tell the user that only Linux, macOS and Windows
are automated. Do not improvise a port.

It prints `KEY=value` lines. Read `NEXT_ACTION`, `NEXT_COMMAND` and
`NEXT_INSTRUCTION`, then do exactly that. After the step, run `next` again.
Repeat until `NEXT_ACTION=done`.

`doctor` is the same check in prose, for the user. `next` is for you.

---

## The loop

```
loop:
  state = next
  if NEXT_ACTION == done:        finish
  if NEXT_ACTION in setup/start/clean/restore:
      run NEXT_COMMAND           (sudo on Linux/macOS, UAC on Windows)
  if NEXT_ACTION == unlock:
      run unlock --queue
      read POWER_CYCLE_NOW -> ask user to power-cycle
      run unlock --wait-only
  if NEXT_ACTION == unlock_wait:
      ask user to cold-boot the box (it is queued, not lost)
      run unlock --wait-only
  if NEXT_ACTION == connect:
      run unlock --wait-only      (the TV dialog only appears after a connect)
      if it still is not attached, ask the user to accept on the TV
  if NEXT_ACTION in power_cycle/adapter/accept_adb/switch_containers:
      give the user NEXT_INSTRUCTION, wait for them, then re-run next
```

Never queue extra parameters, never skip a checkpoint, never run `cleanup`
before the user has seen the clean home.

---

## What `NEXT_ACTION` means

| Action | Who acts | What happens |
|---|---|---|
| `adapter` | user | plug an Ethernet cable/adapter into the PC |
| `setup` | you | install tools, pull images, firewall, set `192.168.10.1/24` |
| `start` | you | start GenieACS + DHCP/DNS/TLS helper |
| `power_cycle` | user | unplug box power, wait 5 s, plug back in (first boot) |
| `unlock` | you + user | queue `USBDebugging`, user cold-boots (second boot), wait for ADB |
| `unlock_wait` | you + user | a task is already queued; user cold-boots, then just wait |
| `connect` | you | ADB port is open but this PC is not attached; run the wait form to connect |
| `accept_adb` | user | tick **Always allow** and press **Allow** on the TV |
| `switch_containers` | user | Docker Desktop → *Switch to Linux containers* |
| `clean` | you | back up, install CleanYourTV v3.6.0, remove manifest packages, set Settings/DNS/sleep, optional apps, reboot, verify |
| `done` | you | verify, then `cleanup` and tell the user to move the cable |

`NEXT_COMMAND` is always a literal command. `NEXT_INSTRUCTION` is what to say to
the user. Do not replace either with a guess.

---

## Linux and macOS: root steps

`setup`, `start`, `stop`, `cleanup` need root on both. `scripts/stb.sh` prints
`NEED_SUDO=1` and `NEXT_COMMAND=sudo ...` and exits `3` if you run it unprivileged.

- Run the `sudo` line. If the terminal can take a password, let the user type it.
- If you cannot type into a password prompt, stop and show the user exactly one
  line: the `NEXT_COMMAND` value from `next`. It is an absolute path, so it
  works from any directory.

- Never use `sudo -n`, never pipe a password, never write a sudoers rule.
- The other steps (`unlock`, `clean`, `restore`, `connect`, `doctor`, `next`)
  never need root.

## Windows: admin steps

`setup` and `cleanup` self-elevate. Tell the user a **UAC prompt** will appear and
to click **Yes**. The elevated window pauses so the result stays readable.

Everything else runs as the normal user. Docker Desktop must be in **Linux
container** mode; if `next` says `switch_containers`, that is a user click, not a
command.

Windows agent gotchas:
- Before cloning a fresh copy, check whether an existing checkout of
  `jio-stb-clean-home` is already on disk or running `eth_server.py` /
  `pass_front.py`.
- If `DOCKER=stopped` while `LAB_ADDRESS=present` and `FIREWALL=present`, ask
  the user to open **Docker Desktop** from the Start menu instead of launching
  it from a command shell that kills child processes on exit.
- Never treat `Requesting administrator rights...` as proof that `cleanup`
  finished. Always verify `docker ps`, helper processes, firewall rules and the
  `Ethernet` lab IP afterwards; if containers or helpers are still running, run
  `.\windows\stb.ps1 stop` (no admin) and give the user the exact Administrator
  PowerShell `cleanup` command.
- When `ADB_DEVICE=unauthorized`, hold a single `adb connect` open while waiting
  (do not disconnect/reconnect every 2 s, which can dismiss the TV dialog).
- On a new firmware where Jio apps still appear after `clean`, inspect **both**
  `LEANBACK_LAUNCHER` and `LAUNCHER` intents — partner bloat such as Jio
  NetVelocity (`com.inn.nvengineer`) does not have `jio` in its package name.

## macOS: admin steps

`setup`, `start`, `stop` and `cleanup` need `sudo`, exactly like Linux. The
script runs Homebrew and Docker as the invoking user (Homebrew refuses root), so
do not wrap individual brew/docker commands in sudo yourself.

- Docker Desktop (or colima) must be running. `setup` starts it and waits.
- If the macOS firewall prompts for `python3`, tell the user to click **Allow**.
  `cleanup` removes the rule `setup` added.
- If `next` names `bootpd` or `Internet Sharing`, the user must turn Internet
  Sharing off (System Settings → General → Sharing) before `start`.
- Do not run `setup` from a root shell without `SUDO_USER`; it needs the normal
  account to own the venv and the Docker context.

---

## The user only does four things

1. **Plug the cable** into the PC and into the box's **LAN** port.
2. **Cold-boot** the box when you say so — unplug the 12 V power, wait 5 s, plug
   it back in. Standby is not enough.
3. **Accept ADB** on the TV once: tick **Always allow**, press **Allow**.
4. **Move the cable** back to the router when you say the box is done.

Say one action at a time. Wait for confirmation before continuing.

---

## Hard rules

1. **Never print, log, or commit personal data.** No Wi-Fi names/passwords,
   serials, MACs, device IDs, public IPs, or the user's LAN addresses. Use
   `<box>`, `<router>`, `<wifi>`.
2. **Never ask for or store a Wi-Fi password.** If you must read one, keep it in
   a variable and never echo it.
3. **Ask before anything destructive** that is not in the standard flow:
   uninstalling a package outside `packages.txt`, disabling a package not on
   the list, factory reset, `adb reboot` outside `clean`, deleting a network
   profile you did not create.
4. **Do not modify firmware, bootloader, or recovery.** Not needed.
5. **Only remove what `packages.txt` lists.** Never touch the `keep` group
   (hardware/TV services, Netflix), system overlays, or `com.droidlogic.*`.
   Never print Wi-Fi SSIDs or credentials from the box.
6. **Verify each step.** A command that returned is not proof; re-run `next`.
7. **Use the user's terminal for `sudo`.** Do not assume passwordless sudo.
8. **Never echo raw tool output that may contain personal data.** The ACS
   device id, serials, SSIDs, MACs and LAN addresses must never be printed,
   pasted or committed. Let the scripts print model/build only, and redact or
   filter any ad-hoc command output before showing it.
9. **Never reuse a previous session's state as proof.** Backups, markers and
   verify reports on disk do not mean the box in front of you is cleaned; follow
   the Session start rule above.

---

## What "done" means

`next` reports `NEXT_ACTION=done` when all of this is true:

- `CLEAN_HOME=yes` — CleanYourTV is the default launcher.
- A per-unit backup and rollback script exist under
  `.state/backups/<model>-<build>/` (never named from the serial).
- Every package in the `core` and `ott` groups of `packages.txt` is
  uninstalled for user 0 (on JHS-series boxes `com.jio.tr069client` stays
  installed because it keeps ADB alive across cold boots), and the `disable`
  group (`stock_settings`) is disabled for user 0 so Wi-Fi and Settings open
  stock Android TV Settings.
- `ota_disable_automatic_update=1`, `adb_enabled=1` and
  `development_settings_enabled=1` persist across reboots without the local ACS.
- AdGuard Private DNS is set (`private_dns_mode=hostname`,
  `private_dns_specifier=dns.adguard-dns.com`) and DNS validation/ad-blocking
  were checked.
- Inactivity sleep is off (`screen_off_timeout=2147483647`,
  `stay_on_while_plugged_in=7`, `sleep_timeout=-1`,
  `screensaver_activate_on_sleep=0`), and `user_setup_complete=1` /
  `tv_user_setup_complete=1`.
- CleanYourTV v3.6.0 has `config.json` with `app_library` + `tile_menu`, its
  permissions (`ACCESS_FINE_LOCATION`, `WRITE_SECURE_SETTINGS`), auto-start
  appops and `GuardRevival` notification listener, is locked as permanent Home
  with `HomeKeyService` + `InputKeyService` bound and `Crashed services: []`.
- Optional apps from `apps.txt` whose APKs are present in `vendor/apps/` (or
  the folder passed with `-AppsDir` / `--apps-dir`) are installed; missing APKs
  are skipped with a warning. Jio Installer may show a one-time TV **ALLOW**
  prompt when it installs an APK.
- The box rebooted once and `verify` passed (or its report is shown): Home key,
  Wi-Fi SSID visible (never print it), clock/date, stock Settings pills, Tile
  Menu, AdGuard DNS, kept services and screenshots saved under
  `.state/backups/<unit>/screenshots/`.
- Netflix and every package in the `keep` group still exist.
- The laptop's networking is restored and the cable is back on the router.

There is no separate `--strict` mode: the expanded `packages.txt` list is the
default. If the user asks to keep a particular OTT app, edit or override the
manifest deliberately and say so; never silently skip a listed package.

---

## Linux and macOS commands (behind `scripts/stb.sh`)

| Action | Command |
|---|---|
| state | `bash scripts/stb.sh next` |
| report | `bash scripts/stb.sh doctor` |
| setup | `sudo bash scripts/stb.sh setup` |
| start | `sudo bash scripts/stb.sh start` |
| unlock (queue) | `bash scripts/stb.sh unlock --queue` |
| unlock (wait) | `bash scripts/stb.sh unlock --wait-only` |
| clean | `bash scripts/stb.sh clean 192.168.10.2:5555` |
| verify | `bash scripts/stb.sh verify 192.168.10.2:5555` |
| restore | `bash scripts/stb.sh restore 192.168.10.2:5555` |
| connect | `bash scripts/stb.sh connect` |
| stop | `sudo bash scripts/stb.sh stop` |
| cleanup | `sudo bash scripts/stb.sh cleanup` |

The commands are identical on macOS; only the laptop-side implementation differs.

## Windows commands (behind `windows/stb.ps1`)

| Action | Command |
|---|---|
| state | `.\windows\stb.ps1 next` |
| report | `.\windows\stb.ps1 doctor` |
| setup | `.\windows\stb.ps1 setup` |
| start | `.\windows\stb.ps1 start` |
| unlock (queue) | `.\windows\stb.ps1 unlock -QueueOnly` |
| unlock (wait) | `.\windows\stb.ps1 unlock -WaitOnly` |
| clean | `.\windows\stb.ps1 clean` |
| verify | `.\windows\stb.ps1 verify` |
| restore | `.\windows\stb.ps1 restore` |
| connect | `.\windows\stb.ps1 connect` |
| stop | `.\windows\stb.ps1 stop` |
| cleanup | `.\windows\stb.ps1 cleanup` |

---

## The procedure, with checkpoints

### 1. Setup (`NEXT_ACTION=setup`)

Linux / macOS: `sudo bash scripts/stb.sh setup`
Windows: `.\windows\stb.ps1 setup`

- Linux installs Docker, `adb`, `curl` and Python/pycryptodome through the
  distro package manager; NetworkManager (`nmcli`) is required for the cable.
- macOS needs Homebrew already installed. It installs `docker`,
  `docker-compose`, `android-platform-tools` and `python` as your user, creates
  `.state/venv` for pycryptodome, and starts Docker Desktop or colima.
  `networksetup` replaces NetworkManager; the application firewall replaces ufw.
- Windows installs Python, `adb` and Docker Desktop through `winget`.
- Pulls the ACS images **before** switching the cable to the lab address.
- Opens the firewall for the cable only (Linux ufw rule by interface, macOS
  allowance for the Python helper, Windows rule for the Ethernet adapter).
- Sets `192.168.10.1/24` with no router/default route.

Checkpoint: `next` shows `LAB_ADDRESS=present`, `FIREWALL` present, Docker
`ready`.

### 2. Start (`NEXT_ACTION=start`)

Linux / macOS: `sudo bash scripts/stb.sh start`
Windows: `.\windows\stb.ps1 start`

Starts GenieACS + MongoDB in Docker, then `eth_server.py` (DHCP, DNS, captive
portal) which starts `pass_front.py` (TLS on 8443/9443).

For a **JHS-series box** (JioOS 2.0, e.g. `JHSC200V5`) add `--jhs`:

Linux / macOS: `sudo bash scripts/stb.sh start --jhs`
Windows: `.\windows\stb.ps1 start -Jhs`

JHS boxes validate the ACS certificate against the system trust store and
reject the default `acs_chain.pem`. `--jhs` mints a leaf signed by the
compromised eMudhra intermediate (`scripts/forge-emudhra-chain.py`, needs
Python `cryptography` and internet once) into `.state/jhs-forged-chain.pem` and
serves it to the helper via `TLS_CERT`. Everything after `start` is the same
loop. Without `--jhs`/`-Jhs` the box never sends an Inform and ADB never opens.

Checkpoint: `next` shows `NBI=up`.

### 3. First cold boot (`NEXT_ACTION=power_cycle`)

Tell the user: *unplug the box's power, wait 5 seconds, plug it back in.*

Checkpoint: `next` shows `BOX_REACHABLE=yes`.

### 4. Unlock (`NEXT_ACTION=unlock`)

Run the **queue** form first:

Linux / macOS: `bash scripts/stb.sh unlock --queue`
Windows: `.\windows\stb.ps1 unlock -QueueOnly`

It deletes stale tasks, queues **only** `Device.JioSTB.USB.USBDebugging=true`,
and restarts `genieacs` so the queue is reloaded. Then it stops and prints
`POWER_CYCLE_NOW=1`.

Tell the user to cold-boot the box again. Then run the **wait** form:

Linux / macOS: `bash scripts/stb.sh unlock --wait-only`
Windows: `.\windows\stb.ps1 unlock -WaitOnly`

`--queue` records that a task is waiting, so if you re-run `next` before the box
boots it reports `NEXT_ACTION=unlock_wait` instead of queueing again. In that
state, the box just needs its cold boot; run the wait form, do not re-queue.

Checkpoint: `next` shows `ADB_DEVICE=device` and a `MODEL`. If the TV shows
*Allow USB debugging?*, the user ticks **Always allow**.

Once ADB is attached, `unlock` reads the model and build, then sets
`development_settings_enabled=1` and `adb_enabled=1` in Android's global
settings so Developer Options and ADB survive reboots without the local ACS.
Expect `Developer Options + ADB enabled and set to survive reboots` before the
command finishes.

Why it is split: the box's connection-request port is closed and its periodic
Inform is 24 h, so a boot is the only reliable trigger. Queueing and booting must
be separate, and the wait must not block before the user knows what to do.

### 5. Clean (`NEXT_ACTION=clean`)

Linux / macOS: `bash scripts/stb.sh clean 192.168.10.2:5555`
Windows: `.\windows\stb.ps1 clean`

The clean step does all of this itself, in order:

1. Backs up the box to `.state/backups/<model>-<build>/` (launcher APK(s),
   `disabled_packages.txt`, existing CleanYourTV `config.json`/wallpapers,
   Android settings) and generates `rollback.ps1` and `rollback.sh`. Never use
   the serial in the folder name. If that folder already has a backup but the
   box is still stock (CleanYourTV is not installed), it is a different unit
   with the same model/build: the old backup is archived as
   `.state/backups/<unit>-<timestamp>/` and a fresh backup is taken for this
   box. An already-cleaned box reuses its own backup.
2. Installs CleanYourTV v3.6.0 (`versionCode 15`), writes `config.json`
   (`app_library: true`, `tile_menu: true`), grants location +
   `WRITE_SECURE_SETTINGS`, allows `AUTO_START`/`APP_AUTO_START` +
   `appops write-settings`, registers `GuardRevival`, sets setup-complete flags,
   locks `com.gathin.tvhome/.MainActivity` as Home and binds `HomeKeyService` +
   `InputKeyService`.
3. Uninstalls every `core` and `ott` package in `packages.txt` for user 0 with
   `pm uninstall --user 0` (Netflix and `keep` packages are untouched). On
   JHS-series boxes `com.jio.tr069client` is deliberately kept: it re-opens ADB
   `:5555` on every cold boot from `persist.iwedia.tr.adb.state=1`, so removing
   it would lock ADB out after the next reboot.
4. Disables the `disable` group with `pm disable-user --user 0` so Wi-Fi and
   Settings open stock `com.android.tv.settings`.
5. Sets `ota_disable_automatic_update=1`, `adb_enabled=1`,
   `development_settings_enabled=1`, AdGuard Private DNS
   (`private_dns_mode=hostname`, `private_dns_specifier=dns.adguard-dns.com`)
   and sleep-off settings (`screen_off_timeout=2147483647`,
   `stay_on_while_plugged_in=7`, `sleep_timeout=-1`,
   `screensaver_activate_on_sleep=0`).
6. Installs optional apps listed in `apps.txt` when their APKs exist in
   `vendor/apps/` or the folder passed with `-AppsDir` / `--apps-dir`; missing
   APKs are skipped with a warning.
7. When Jio Installer is installed, launches it to auto-accept its local ADB
   (`Always allow`) prompt, pushes a temp APK to
   `/sdcard/Download/jio-installer-default.apk` and opens it in Cx File Explorer
   to pick the **second `Package installer`** row (green icon) -> **`ALWAYS`**
   (then presses Back and removes the temp APK), and sets Jio Installer as the
   system-wide `content://` default APK installer (waiting 3 s before reboot
   so Android flushes `package-restrictions.xml`).
8. Hides every other launchable app from the CleanYourTV homescreen **without
   uninstalling it** (via `dock_apps`, `fill_dock: false`, and `hidden_apps`
   in `config.json`), keeping only Netflix, Cx File Explorer, NetMirrorTV,
   TizenTube Cobalt and Settings visible on Home (Jio Installer stays installed
   and accessible in the App library).
9. Reboots once, waits for ADB, then runs `verify` and writes
   `.state/backups/<unit>/verify.txt` plus screenshots. Use `-NoReboot` /
   `--no-reboot` only if the user wants to reboot later, then run `verify`.

Checkpoint: `next` shows `CLEAN_HOME=yes`, the box lands on CleanYourTV after the
reboot, and `verify` reports `0 fail` (or the failures are explained to the user
with the report path). Report model/build only — never print the Wi-Fi SSID,
serials, MACs or LAN addresses.

### 6. Cleanup (`NEXT_ACTION=done`)

Linux / macOS: `sudo bash scripts/stb.sh cleanup`
Windows: `.\windows\stb.ps1 cleanup`

Stops the stack, removes the firewall rule, deletes `jio-stb-direct` (Linux) or
restores the saved macOS service configuration, and re-activates the previous
connection.

Then tell the user to move the cable back to the router.

Optional router-side hardening (user's call, after `clean`/`verify`): sinkhole
`acs.oss.jio.com`, `tr069.jio.com`, `jiodeviceheartbeat-v4.jio.com` and
`jiodeviceheartbeat-v6.jio.com` in the router's DNS blocker (OpenWrt `dnsmasq`,
AdGuard Home, Pi-hole), then cold-reboot the box to clear its DNS cache. Do not
do this during unlock/clean - the local lab helper answers `acs.oss.jio.com`.
Because `clean` enables AdGuard Private DNS (DNS-over-TLS), router DNS blocks are
bypassed until the box's Private DNS is Automatic/Off or the router blocks port
853. See README "Router-level DNS block (optional)".

---

## Model behaviour

| Model | Notes |
|---|---|
| `JMSC200A` | Tested, firmware `25.1.23`. Clean result is persistent; Developer Options + ADB (`development_settings_enabled=1`, `adb_enabled=1`) persist across reboots without the ACS. |
| `JMSD200A` | Tested, firmware `25.1.9`. Same result; persistent Developer Options + ADB verified across reboots without the ACS. Also rejects `Device.JioSTB.FOTA.*` and `Device.JioSTB.USB.DebugValidityDate` with `9007`; queue only `USBDebugging`. |
| `JMSK200A` | Listed as supported upstream, **not tested**. Expect the `JMSC200A` path. |
| `JHSC200` (JHS / JioOS 2.0, e.g. `JHSC200V5`) | Needs `start --jhs` (Windows: `start -Jhs`) so the helper serves the forged eMudhra chain; see `NOTICE.md`. Then the same loop. **Never uninstall/disable `com.jio.tr069client` on JHS** — it re-opens ADB `:5555` on every cold boot from `persist.iwedia.tr.adb.state=1`; `clean`/`verify` skip it automatically on JHS. Queue only `USBDebugging` first; only if port 5555 stays closed, ask the user before adding `DebugValidityDate` like upstream does (after approval: `unlock --queue --jhs` / `unlock -QueueOnly -Jhs`, which queues `USB.DebugValidityDate=2037-01-01T00:00:00.000Z` only). Firmware `11.4.5+` removes the eMudhra root CAs and blocks this path. |
| Other families | Different certificate chain. **Stop** and tell the user it is unsupported. |

`next` prints `MODEL=` once ADB is connected. Before ADB exists, the model is on
the box or in Settings → About. Report the model and firmware, never the serial
or device ID.

---

## When a step fails

Always re-run `next` first and read the state. Then:

| State | Fix |
|---|---|
| `IFACE=` empty | user plugs the cable/adapter; Linux can pass `IFACE=enpXsY`, macOS `IFACE=en5` |
| `DOCKER=missing/stopped` | `setup` installs/starts it; Windows: open Docker Desktop once; macOS: open Docker Desktop or run `colima start` |
| `DOCKER=windows-containers` | Windows: switch to Linux containers |
| no DHCP lines, macOS | Internet Sharing (`bootpd`) is on — turn it off in System Settings → General → Sharing |
| `Homebrew is required` | give the user the installer line printed by `setup`, then re-run it |
| `LAB_ADDRESS=missing` | `setup` |
| `NBI=down` | `start`; if it still fails, show the container logs |
| `BOX_REACHABLE=no` | cable in LAN port, then cold boot |
| `ADB_PORT=closed`, `UNLOCK_QUEUED=no` | `unlock` (queue → cold boot → wait) |
| `ADB_PORT=closed`, `UNLOCK_QUEUED=yes` | user cold-boots, then `unlock --wait-only` |
| `ADB_DEVICE=unauthorized` | user accepts the dialog on the TV |
| `ADB_PORT=open`, `ADB_DEVICE=no/offline` | `unlock --wait-only` (connect first; the dialog only appears after that) |
| `ADB_DEVICE=offline` | `adb kill-server`, then `unlock --wait-only` |
| `CLEAN_HOME=no` after clean | re-run `clean`, then reboot the box |
| `verify` reports a failure | read `.state/backups/<unit>/verify.txt`; re-run `verify`, or `restore` to roll back the box |
| optional app skipped | APK not in `vendor/apps/` (see `apps.txt`); add it or pass `-AppsDir` / `--apps-dir` |
| `9007 Invalid parameter value` | stale bad task; `unlock --queue` clears it — do not add parameters |
| two devices listed | `adb disconnect <old-ip>:5555` |
| OTA brought ads back | re-run `clean` |

Do not loop more than twice on the same failure. Re-run `next`, and if the state
did not change, explain the exact line to the user instead of guessing.

Linux / macOS logs:

```bash
tail -n 40 "vendor/STB-Comprehensive-Guide/Enable DeveloperOptions/eth_server.log"
tail -n 40 "vendor/STB-Comprehensive-Guide/Enable DeveloperOptions/tls/pass_front.log"
```

Windows logs:

```powershell
$G = "vendor\STB-Comprehensive-Guide\Enable DeveloperOptions"
Get-Content "$G\eth_server.log" -Tail 40 -Wait
Get-Content "$G\tls\pass_front.log" -Tail 40 -Wait
```

---

## Rollback

Linux / macOS: `bash scripts/stb.sh restore 192.168.10.2:5555` (box) and `sudo bash scripts/stb.sh cleanup` (laptop)
Windows: `.\windows\stb.ps1 restore` and `.\windows\stb.ps1 cleanup`

`restore` runs the per-unit rollback from `.state/backups/<unit>/` when present:
it restores the backed-up stock launcher APK, reinstalls/re-enables every
`core`, `ott` and `disable` package, restores the saved CleanYourTV config and
wallpapers, and puts the captured Android settings (OTA, Private DNS, sleep,
accessibility, screensaver, setup flags) back. Optional apps installed by clean
are removed unless `--keep-apps` / `-KeepApps` is passed. Without a backup it
falls back to reinstalling the manifest packages and clearing the clean
settings. CleanYourTV stays installed; remove it with
`adb uninstall com.gathin.tvhome`. Restore leaves Developer Options and ADB
enabled; to turn them off too run
`adb -s 192.168.10.2:5555 shell 'settings put global adb_enabled 0; settings put global development_settings_enabled 0'`.
A factory reset also undoes everything but wipes apps and logins.

---

## Communication

- One physical action at a time. Wait for the user to confirm.
- When the agent harness supports interactive multiple-choice prompts, use
  clickable options instead of making the user type short confirmations
  (booting, setup ready, TV checked, cleanup, commit/push).
- `start` installs the GenieACS 1-boot `jio-usb-debug` provision/preset so a
  brand-new box unlocks on its **first** cold boot; check port 5555 after boot
  #1 and only fall back to `unlock -QueueOnly` (using `acs.py wait --since` so
  an earlier box in MongoDB is never picked) + boot #2 if port 5555 is still
  closed.
- Say what you are about to run and why, in plain language **before** starting
  it. If a step runs in the background, say so and give a short status when it
  finishes; do not leave the user guessing what is happening.
- When a step is slow (Docker pull, boot, TLS wait), say so instead of going quiet.
- Report the model and firmware, never the serial or device ID.
- If you are unsure whether a package is safe to disable, leave it enabled.
- End with: what changed, what still works, and how to undo it.

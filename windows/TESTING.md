# Testing the Windows port on real hardware

This is the manual test card for `windows/stb.ps1`. CI covers parse, `help`,
`doctor` and the GenieACS queue logic; this covers the part CI cannot: DHCP/DNS
on a physical Ethernet port, the box checking in, and ADB over the cable.

Tick each **checkpoint** before moving on. One box at a time.

---

## Before you start

- [ ] Windows 10/11 PC, admin account, internet on Wi-Fi
- [ ] One LAN cable and the box's 12 V adapter + remote
- [ ] Model + firmware written down for each box (printed on the box or in
      Settings → About)
- [ ] ~20 minutes per box, and **two cold boots** each

A USB-to-Ethernet adapter is recommended: the script then owns only that
adapter's address and firewall, and your built-in network is untouched.

Open **PowerShell** in the repo folder:

```powershell
cd path\to\jio-stb-clean-home
```

---

## Per box

### 0. Baseline

```powershell
.\windows\stb.ps1 doctor
```

- [ ] **Checkpoint:** it prints a `N pass, N warn, N fail` summary.
- Note anything it says is held by another process. On a normal desktop,
  **Internet Connection Sharing** is the usual owner of UDP 67/53, and a local
  web server or `System` can hold TCP 80.

Save the output for the report:

```powershell
.\windows\stb.ps1 doctor *> "$env:USERPROFILE\Desktop\doctor-before.txt"
```

### 1. Prepare the laptop

Plug the cable into the **box's LAN port** (not the router), then:

```powershell
.\windows\stb.ps1 setup
```

Accept the admin prompt. First run installs Docker Desktop/Python/adb and pulls
the images; it can take several minutes and Docker Desktop may ask for WSL 2.

- [ ] **Checkpoint:** `Laptop is ready.` and `doctor` shows `192.168.10.1/24`
      present, firewall rules present, Docker in Linux containers.

### 2. Start the server

```powershell
.\windows\stb.ps1 start
```

- [ ] **Checkpoint:** `Stack is up.` and the tail shows DHCP/DNS listening.

### 3. Cold-boot the box

Unplug the box's power, wait 5 seconds, plug it back in.

- [ ] **Checkpoint:** DHCP `Discover → Offer 192.168.10.2 → ACK`, then HTTP 204,
      then `DNS acs.oss.jio.com → 192.168.10.1`, then a TLS POST.

Watch the log if it is quiet:

```powershell
$G = "vendor\STB-Comprehensive-Guide\Enable DeveloperOptions"
Get-Content "$G\eth_server.log" -Tail 40 -Wait
```

### 4. Enable ADB

```powershell
.\windows\stb.ps1 unlock
```

It clears stale tasks, queues **only** `USBDebugging`, restarts `genieacs`, then
asks for a **second cold boot**. Use the remote to accept
`Allow USB debugging?` → tick **Always allow**.

Once connected, it sets `development_settings_enabled=1` and `adb_enabled=1` so
Developer Options and ADB persist across reboots without the local ACS.

- [ ] **Checkpoint:** `adb devices` shows `192.168.10.2:5555  device`.
- [ ] **Checkpoint:** `Developer Options + ADB enabled and set to survive reboots`.
- [ ] **Checkpoint:** after a reboot without the local server,
      `adb -s 192.168.10.2:5555 shell settings get global adb_enabled` prints `1`.

### 5. Clean the box

```powershell
.\windows\stb.ps1 clean
```

- [ ] **Checkpoint:** backup created under `.state\backups\<unit>\` with
      `rollback.ps1` (no serial in the folder name).
- [ ] **Checkpoint:** CleanYourTV v3.6.0 installed, `config.json` has
      `app_library` + `tile_menu`, Home resolves to
      `com.gathin.tvhome/.MainActivity`, and `HomeKeyService` +
      `InputKeyService` are bound (`Crashed services: []`).
- [ ] **Checkpoint:** `pm list packages` no longer shows the `core`/`ott`
      packages from `packages.txt`; Netflix and the `keep` services remain.
- [ ] **Checkpoint:** Settings/Wi-Fi resolve to `com.android.tv.settings/*`.
- [ ] **Checkpoint:** optional apps from `apps.txt` installed when their APKs
      were in `vendor\apps\`; Jio Installer may ask for a one-time **ALLOW**
      prompt on the TV.
- [ ] **Checkpoint:** the box rebooted once and `verify` reports `0 fail`
      (report in `.state\backups\<unit>\verify.txt`, screenshots in
      `screenshots\`).
- [ ] After the reboot it lands on CleanYourTV with no Jio launcher/ads; the
      Home key, Wi-Fi SSID, clock/date, Settings pills, Tile Menu and AdGuard
      DNS all work, and inactivity sleep stays off.
- [ ] Optional: run `.\windows\stb.ps1 restore` once to confirm rollback puts
      the stock launcher and packages back, then clean again if needed.

### 6. Restore the laptop

```powershell
.\windows\stb.ps1 cleanup
```

- [ ] **Checkpoint:** `192.168.10.1/24` gone, firewall rules gone, DHCP back on,
      internet works. Then move the cable back to the router.

---

## If something fails

Record the exact error line, then run:

```powershell
.\windows\stb.ps1 doctor *> "$env:USERPROFILE\Desktop\doctor-after.txt"
```

Common causes and fixes are in the README's **Troubleshooting** table under
**Windows**. The top three on a home PC:

| Symptom | Likely cause |
|---|---|
| `UDP 67 is held by ...` | Internet Connection Sharing is on — turn it off for that adapter |
| `Docker Desktop is using Windows containers` | tray icon → *Switch to Linux containers* |
| `Docker Desktop is not running` | open it once and finish the WSL 2 setup, then re-run |

---

## What to report back

For each box:

- model and firmware string
- `doctor-before.txt` / `doctor-after.txt`
- `.state\backups\<unit>\verify.txt` and the screenshots (no personal data)
- which checkpoint stopped, with the exact line
- whether Developer Options + ADB were still enabled after the final reboot
  (`development_settings_enabled=1`, `adb_enabled=1`), and whether Home key,
  Wi-Fi SSID, clock/date, Settings pills, Tile Menu, AdGuard DNS and sleep-off
  verified

Do **not** include serial numbers, MAC addresses, device IDs, Wi-Fi names or
Wi-Fi passwords in a report.

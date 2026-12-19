---
description: Back up, clean and verify a Jio STB over a LAN cable
agent: build
---

Read `AGENTS.md` and `README.md` first. Then drive the whole procedure yourself;
I only touch the box when you ask.

The clean step backs up to `.state/backups/<unit>/`, installs CleanYourTV v3.6.0
with its config/permissions/home lock, removes the `packages.txt` Jio/OTT
packages for user 0, sets stock Android TV Settings, AdGuard DNS and sleep-off,
installs optional apps from `apps.txt` when their APKs are present, reboots once
and verifies. Report model/build only and never print Wi-Fi SSIDs, serials, MACs
or LAN addresses.

Detect my OS first:
- Linux: run `bash scripts/stb.sh next`
- macOS: run `bash scripts/stb.sh next`
- Windows: run `.\windows\stb.ps1 next`
- Anything else: stop and explain that only Linux, macOS and Windows are automated.

Session rule: treat every new chat as a new device. If I say "start", begin at
the top and run the full loop (setup -> start -> cold boot -> unlock -> clean ->
verify -> cleanup), ignoring state or backups from earlier sessions. Only if I
explicitly say "ADB activated" may you skip setup/start/unlock and go directly
to the next step (clean, or verify if already cleaned), then cleanup. If next
reports setup/start/unlock despite "ADB activated", tell me and run only the
printed command needed to reach the box. Never echo raw output that may contain
device IDs, serials, SSIDs, MACs or LAN addresses, and say what you are about
to run before starting it.

Then loop:

1. Read `NEXT_ACTION`, `NEXT_COMMAND` and `NEXT_INSTRUCTION` from `next`.
2. Run `NEXT_COMMAND` when there is one. On Linux and macOS, `setup`, `start`,
   `stop` and `cleanup` need `sudo`; if you cannot type into the password prompt,
   give me the exact `NEXT_COMMAND` line and wait.
3. For `unlock`: run the queue form, tell me to cold-boot the box, then run the
   wait form. Wait for me to confirm each physical action.
4. For `connect`, run `NEXT_COMMAND` — it attaches ADB, which is what makes the
   TV dialog appear.
5. For `power_cycle`, `adapter`, `accept_adb` or `switch_containers`, give me
   `NEXT_INSTRUCTION` and wait.
6. Re-run `next` after every step.
7. Stop at `done`, then run `cleanup` and tell me to move the cable back.

Only ask me to: plug the cable, cold-boot the box (twice), accept the ADB dialog
on the TV, and move the cable back. Ask before anything destructive, never print
my Wi-Fi password, serial number, MAC address or IP addresses, and verify each
step with `next` before moving on.

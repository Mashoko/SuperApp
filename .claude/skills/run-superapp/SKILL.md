---
name: run-superapp
description: Run, start, launch, drive or screenshot the Africom SuperApp / CatchApp Flutter app on Linux (desktop build on a private Xvfb display, clicked and typed into with xdotool), and run its Flutter and backend tests. Use when asked to run the app, see a screen, click through a flow, or check a UI change in the real app.
---

# Run the SuperApp (Flutter, Linux desktop)

There's no phone or emulator here, so the app runs as the Flutter **Linux desktop** build. The driver `.claude/skills/run-superapp/driver.sh` starts it on a private Xvfb display (`:99`), resizes the window to phone size (412x880), and gives you `ss` (screenshot), `click`, `type`, `key`, `wait` and `log`. Paths are relative to the repo root. Screenshots go to `/tmp/superapp-run/` (or `$OUT`). **Open and look at each screenshot.**

The app talks to **live** services: Afri Com gRPC/SIP and the Render backend `https://superapp-diht.onrender.com` (hard-coded in `lib/services/*.dart`). It signs in with whatever credentials are already stored on this machine. Don't add to the cart, place orders or pay on a real account unless the user asks you to.

## Prerequisites

Already present on this machine: Flutter (snap), `Xvfb`, `xdotool`, and `python3` with Pillow. Screenshots use `PIL.ImageGrab.grab(xdisplay=...)`, since there's no ImageMagick or scrot here.

## Build

```bash
.claude/skills/run-superapp/driver.sh build
```
This runs `flutter build linux --debug` → `build/linux/x64/debug/bundle/superapp`. An incremental build takes about a minute.

## Run (agent path)

```bash
D=.claude/skills/run-superapp/driver.sh
$D start                                   # Xvfb :99 + app, window 412x880 at 0,0
$D wait 'Login Flow: Login Completed' 90   # signed in (stored credentials); the splash shows until then
$D ss home                                 # -> /tmp/superapp-run/home.png
$D click 212 390                           # window coords: "Bills" in Quick services
$D ss bills                                # "Coming soon" screen
$D click 205 588                           # "Go Back"
WAIT=4 $D click 253 817                    # bottom nav: Shop (WAIT = seconds after click, default 2)
$D click 200 31                            # search box
$D type 'beef'
WAIT=3 $D key Return                       # results come from the network; ss too early shows the old list
$D ss shop_search
$D log 30                                  # app stdout ([gRPC] / [HTTP] lines)
$D stop                                    # kills app + Xvfb via pid files
```

Coordinates at 412x880. These were clicked and work: Bills 212,390 · Go Back 205,588 · bottom-nav Shop 253,817 · Shop search 200,31 · Shop cart icon 371,32. These were only read off the home screenshot, so check them with `ss` before relying on them: Call 53,395 · Shop 133,395 · Pay 292,395 · bottom-nav Home 62,817 · Explore 158,817 · Account 349,817.

## Run (human path)

```bash
GDK_BACKEND=x11 ./build/linux/x64/debug/bundle/superapp
```
This opens a window on the user's desktop. Without `GDK_BACKEND=x11` it crashes on this machine; see Gotchas.

## Test

```bash
flutter test test/features/shopping test/services       # one folder at a time
cd backend && npx jest --runInBand                       # backend: mongodb-memory-server, no network
```
- Run Flutter tests **by folder**. `flutter test` on every file at once was killed (exit 137).
- **Never run `test/grpc_balance_test.dart`.** It sends real `RechargeAccount` calls to a real account.
- `test/features/home/explore_tab_test.dart` has 6 known failures on `main` too.
- The backend tests blank all `PAYNOW_*` variables (`backend/tests/setup-env.js`), so they never reach the live Paynow integration configured in `backend/.env`.

## Gotchas

- **Wayland/GNOME crash.** Launched normally on the desktop, the app aborts with exit code 133: `GLib-GIO-ERROR: Settings schema 'org.gnome.settings-daemon.plugins.xsettings' does not contain a key named 'antialiasing'`. GTK's Wayland path reads a GNOME key that this GNOME no longer has. `GDK_BACKEND=x11` (XWayland) avoids it; the driver always sets it.
- **The default window is wider than a phone.** On a 430 px wide Xvfb screen you only see the left slice: a gradient and a blob. `start` resizes to 412x880 so layouts match a phone.
- **Several X windows per process.** GTK creates 10x10 helper windows, and more appear after typing. `xdotool search --pid … | tail -1` then picks a helper, and screenshots come out as a 10x10 black square. `start` saves the visible main window id to `$OUT/win.id`, and every command reuses it.
- **Sign-in takes 10–30 s** (gRPC balance retries, then the alias lookup). A screenshot right after `start` shows the CatchApp splash with a spinner, so use `wait 'Login Flow: Login Completed'`.
- **The first click right after sign-in was ignored about half the time** (2 of 3 runs at a 2 s settle) while the home screen finished rebuilding. With 6 s it worked in 3 of 3 runs, so `wait` now pauses `SETTLE` seconds (default 6) after the line appears. `click` also moves the pointer and pauses 0.3 s before pressing. After any click that matters, check the result with `ss`.
- **The last log line may be a SIP `registrationFailed … 401 Unauthorized`.** It showed up while another copy of the app, signed in to the same account, was open on the desktop. The cause isn't confirmed. Shop and Bills still worked.
- **Never stop things with `pkill -f <pattern>` or `pgrep -f`.** The pattern also matches the shell running the command, so `pkill -f "bundle/superapp"` killed its own command (exit 144). `pgrep -f "Xvfb :99"` reported "still up" because it found itself. Use the driver's `stop` (pid files), or `pgrep -x Xvfb` / `ps -C superapp`.
- **Payment flows can't be fully exercised against Render** until the `shop-payments` backend is deployed there. Checkout also needs items in a real cart. See `backend/docs/payments.md`.
- In test runs (not this driver), the theme's Google Fonts (Inter) can't download, so text falls back to a block font. That's a test artifact; the real app renders Inter.

## Troubleshooting

| Symptom | Fix |
|---|---|
| Exit code 133, `GLib-GIO-ERROR … 'antialiasing'` | Launch with `GDK_BACKEND=x11` (the driver does). |
| Screenshot is a tiny black square | The main window id was lost. Run `driver.sh stop`, then `driver.sh start`, which saves `win.id`. |
| Screenshot shows only the splash and spinner | Sign-in isn't finished: `driver.sh wait 'Login Flow: Login Completed' 90`. |
| `driver: already running` | `driver.sh stop` first. |
| `flutter test` (all files) exits 137 | Run per folder, and leave out `grpc_balance_test.dart`. |

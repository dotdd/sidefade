# Sidefade

Sidefade is a small macOS menu bar app built for Apple Studio Display and Studio Display XDR setups. Use one shortcut to turn off the displays you choose while keeping your main display on. You can also have selected displays match the brightness of one sensor-equipped display.

![Two matching Studio Displays. The landscape display shows a coastal scene while the portrait display is off.](docs/images/sidefade-hero.jpg)

## Why Sidefade

Sidefade began as a shortcut to turn off a portrait display while a video played on the main screen.

Apple’s Studio Display XDR has a rear ambient light sensor in addition to the front one. On this desk, light from behind the displays could make two screens sitting side by side settle at different brightness levels with **Automatically adjust brightness** enabled. Sidefade lets one display adjust to the room while the other selected displays follow its brightness. [Apple’s Studio Display XDR technology overview](https://www.apple.com/ca/studio-display-xdr/pdf/Studio_Display_XDR_Technology_Overview_White_Paper.pdf#page=13)

## Install

Download `Sidefade.zip` from [GitHub Releases](https://github.com/dotdd/sidefade/releases), unzip it, and move Sidefade.app to Applications. The download is built for Apple silicon and is ad hoc signed. You can also build the app from source using the instructions below.

## Turn off displays

<img src="docs/images/display-shortcut.png" width="720" alt="Press Control–Command–B to switch off the selected portrait display while keeping the main display on">

1. Open **Shortcut Displays** in Sidefade’s menu bar menu. Choose **All Non-Primary External Displays** to switch off all eligible displays, or check individual displays to make a group.
2. Press **Control–Command–B** to switch off the group. Press it again to bring the displays back.
3. **Control–Command–R**, **Restore Displays**, and quitting Sidefade also bring the displays back.

<img src="docs/screenshots/shortcut-displays.png" width="249" alt="Shortcut Displays menu with two non-primary displays selected">

Sidefade keeps the main and built-in displays on. Landscape and portrait displays are eligible. Turn off display mirroring in System Settings before using the shortcut.

**All Non-Primary External Displays** uses the displays connected each time you press the shortcut. Individual choices are remembered across reconnects. If you have only one eligible display, Sidefade checks it for you by default. A saved shortcut display carries over when you upgrade.

Sidefade uses the numbered display names from **System Settings → Displays** when available. It remembers each display by its UUID, so it can distinguish displays with the same name.

## Brightness sync

<img src="docs/images/brightness-flow.png" width="720" alt="Room light sets the source display’s automatic brightness. The two synced displays follow it to the same 48 percent in this example.">

Open **Brightness Sync**, turn on **Sync Brightness**, and check the displays you want to match. The default source is **Main Display (Automatic)** when the main display reports ambient light sensor support. Use **Brightness Source** to choose a specific sensor-equipped display. Changing the source keeps the other displays in the group, including the previous source.

<img src="docs/screenshots/brightness-sync.png" width="335" alt="Brightness Sync menu showing one Studio Display XDR as the source and two displays matched to it">

- Leave **Automatically adjust brightness** enabled on the source if you want the group to respond to ambient light. Manual changes on any synced display still apply to the whole group, with smooth transitions on the followers.
- Sidefade temporarily disables automatic brightness on each follower. It restores the original setting when a display becomes the source, leaves the group, or sync stops.
- **Shortcut Displays** has its own selection. Displays that stay on keep syncing while the source is available. If you unplug the source or turn it off, syncing pauses and resumes when it returns.
- Disable MonitorControl’s brightness syncing (or quit it) while Sidefade syncs your displays. Sidefade can interpret brightness changes from another app as manual adjustments, so two controllers can overwrite each other’s changes.

The menu reports the current match or a native-control error. Brightness control uses Apple's private DisplayServices API, rather than DDC or a software overlay. Matching native brightness percentages is not a measurement of equal physical luminance; use the same display preset and matching True Tone settings for a closer visual match. Different panels, HDR content, and presets can still affect perceived brightness.

Sidefade saves each synced display’s original sensor setting atomically in `~/Library/Application Support/Sidefade/brightness-recovery.json` before changes. Relaunching with sync enabled keeps those original settings available. Turning sync off or using `--restore` restores them. Unplugged displays retain a pending recovery entry until they are available again. A force quit cannot restore sensor settings immediately.

## Updates

Choose **Check for Updates…** from the menu bar to check for a release. Turn on **Automatically Install Updates** to check in the background and install a downloaded update when you quit Sidefade. Automatic updates are off by default.

In-app updates are available from Sidefade 0.6.0 onward. Sidefade uses Sparkle to verify the signed update feed and downloads. [Sparkle](https://sparkle-project.org/)

## Language

Sidefade follows your preferred macOS language. To choose a different language for Sidefade, open **System Settings → General → Language & Region** and add Sidefade under **Applications**. Relaunch Sidefade to apply the change.

## Build

Requires macOS 13+ and Xcode Command Line Tools (`xcode-select --install`). Swift Package Manager fetches the pinned Sparkle framework on the first build.

```sh
bash scripts/build-app.sh
open dist/Sidefade.app
```

The app is signed locally with an ad hoc signature. The build targets the current Mac’s architecture and creates `dist/Sidefade.zip`.

To prepare a GitHub release, update [RELEASE_NOTES.md](RELEASE_NOTES.md), build the app, then run `bash scripts/prepare-update.sh` on the Mac that holds Sidefade’s signing key in Keychain. Attach `dist/Sidefade.zip` and `dist/appcast.xml` to the same release. Use the bundle version from `CFBundleShortVersionString` with a `v` prefix for the release tag and use `RELEASE_NOTES.md` for the release description.

## Launch at login

Click **Launch at Login** in Sidefade’s menu to have macOS start it automatically when you log in. Click it again to disable automatic startup; Sidefade keeps running until you quit it. The checkbox reads the actual macOS registration state, including changes made in System Settings.

If macOS requires approval, the checkbox is mixed and an **Approve Launch at Login in System Settings…** item appears. Allow Sidefade in **System Settings → General → Login Items** to finish enabling it. Clicking the mixed checkbox cancels the pending registration.

Keep Sidefade in Applications before enabling launch at login. When Sidefade starts, it resumes brightness sync according to your saved setting. The shortcut group switches off when you use the shortcut or menu action.

## Checks and recovery commands

```sh
# Tests exercise display switching safety, recovery, brightness matching, sensor ownership, and reconnects.
bash scripts/check.sh

# Read-only hardware and API checks (never switch a display):
dist/Sidefade.app/Contents/MacOS/Sidefade --diagnose
dist/Sidefade.app/Contents/MacOS/Sidefade --list
dist/Sidefade.app/Contents/MacOS/Sidefade --brightness
dist/Sidefade.app/Contents/MacOS/Sidefade --login-item status
dist/Sidefade.app/Contents/MacOS/Sidefade --smoke-test

# Emergency recovery, including after an abnormal exit:
dist/Sidefade.app/Contents/MacOS/Sidefade --restore
```

The optional two-display hardware check verifies manual syncing between the chosen source and one synced display while Sidefade is running. It briefly changes the synced display’s brightness by five percentage points, checks that both displays match, then restores the source’s starting value and checks that the synced display follows. This test changes real display brightness.

```sh
CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-module-cache" swift run --disable-sandbox --cache-path "$PWD/.build/cache" --config-path "$PWD/.build/config" --security-path "$PWD/.build/security" BrightnessLiveChecks
```

## Behavior and recovery

Sidefade disconnects the selected displays from the macOS desktop for the current login session using Apple’s private SkyLight display configuration API. How the panels sleep depends on the connected hardware.

macOS may move windows to active displays when the shortcut group switches off. Sidefade restores the saved display arrangement when the original set of displays is connected again. macOS manages resolution, rotation, and individual window positions.

Before switching, Sidefade saves the group and display arrangement in `~/Library/Application Support/Sidefade/recovery.json`. It checks that switching succeeded and attempts to restore the group if a switch fails, the original main display disconnects, or the Mac sleeps or wakes. Reopening after a crash also attempts restoration. After a force quit, reopen Sidefade or use `--restore`.

If a display fails to reconnect, Sidefade brings back the other displays and saves the recovery record for another attempt. Check the cables and choose **Restore Displays** again. Reconnecting the display or logging out and back in can also help if macOS rejects restoration.

Private macOS APIs can change with system updates.

## Inspiration

Lunar’s display switching and MonitorControl’s brightness controls inspired Sidefade’s two menu bar controls for Studio Display setups. [Lunar](https://github.com/alin23/Lunar) · [MonitorControl](https://github.com/MonitorControl/MonitorControl)

## Buy me a coffee

If you enjoy using Sidefade, you can support its development with a coffee. [Buy me a coffee on PayPal](https://www.paypal.com/paypalme/didierma/5USD)

## Implementation references

Sidefade samples brightness every 100 ms and smooths changes on each synced display at up to 50 updates per second with a 70 ms response time. Each transition tracks the latest brightness target. Sidefade uses the regular brightness setter because Apple’s private smooth setter set a Studio Display XDR to full brightness during a hardware check. The app confirms writes before forwarding manual adjustments to avoid feedback, with a 0.2 percentage-point matching tolerance and a three-second acknowledgement window.

- [Display configuration in displayplacer](https://github.com/jakehilborn/displayplacer/blob/master/src/DisplayPlacer.c)
- [Native brightness control in MonitorControl](https://github.com/MonitorControl/MonitorControl/blob/main/MonitorControl/Model/AppleDisplay.swift)
- [DisplayServices declarations in Lunar](https://github.com/alin23/Lunar/blob/master/Lunar/DDC/Lunar-Bridging-Header.h)

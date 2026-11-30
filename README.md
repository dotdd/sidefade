# Sidefade

Sidefade is a macOS menu bar app that matches the brightness of selected non-primary external displays to your main display. You can also choose one non-primary external display to turn off and back on with a keyboard shortcut.

## Install

Download `Sidefade.zip` from [GitHub Releases](https://github.com/dotdd/sidefade/releases), unzip it, and move Sidefade.app to Applications. The download is built for Apple silicon and is ad hoc signed. You can also build the app from source using the instructions below.

## Updates

Choose **Check for Updates…** from the menu bar to check for a release. Turn on **Automatically Install Updates** to check in the background and install a downloaded update when you quit Sidefade. Automatic updates are off by default.

The first version with in-app updates is 0.6.0. Install it once from GitHub Releases to enable future updates. Sidefade uses Sparkle to verify the signed update feed and downloads. [Sparkle](https://sparkle-project.org/)

## Use

1. Open Sidefade.app.
2. Open **Shortcut Display** in the menu bar and choose one of your non-primary external displays. The **Automatic** option picks it for you when exactly one non-primary external display is connected.
3. Press **Control–Command–B** to switch that display off. Press it again to bring the display back.
4. **Control–Command–R**, **Restore Display**, or quitting the app also restores it.

The main display and built-in displays are protected. Sidefade refuses to switch off the last active screen or operate on a mirrored setup. It remembers your choice by display UUID, so it can distinguish displays with the same name. Both landscape and portrait displays are eligible.

Display names come from macOS MonitorPanel, matching the numbered names in **System Settings → Displays**. AppKit's `NSScreen.localizedName` is used only if MonitorPanel is unavailable. All selection, brightness control, and recovery continue to use display IDs and UUIDs rather than names.

## Brightness sync

Use **Brightness Sync Displays** to select any combination of non-primary external displays to follow the main display’s brightness. This selection is independent of **Shortcut Display**. **Sync Brightness to Main Display** turns syncing for your selection on or off. On a new setup with exactly one non-primary external display, Sidefade adds it automatically. When upgrading from an earlier version, Sidefade carries over your saved display choice.

- Leave **Automatically adjust brightness** enabled on the main display if you want the selected displays to follow its sensor. Manual changes on a selected display also sync to the main display and the rest of the group. A change to the main display takes priority when it happens at the same time.
- Sidefade temporarily disables automatic brightness on each selected display. It restores a display’s original setting when you deselect it, disable syncing, or quit the app.
- Sidefade compares native brightness values every 0.1 seconds. Each synced display transitions smoothly at up to 50 updates per second, with a 70 ms response time. Adjustments on the main display still use the native brightness controls. Each transition tracks its latest target and stops when it settles, syncing is disabled, the display configuration changes, or the system sleeps. Sidefade uses the regular brightness setter because Apple’s private smooth setter incorrectly set a Studio Display XDR to full brightness during a hardware check. Sidefade confirms each display’s previous brightness update before forwarding a new adjustment from that display. This prevents feedback and avoids redundant writes when values match within 0.2 percentage points. Continued slider drags and delayed acknowledgements are handled separately from automatic source changes, with a three-second acknowledgement window.
- The remaining selected displays keep syncing while the shortcut display is off. Sync pauses briefly while Sidefade switches displays and resumes after the change. During sleep, sync pauses until the Mac wakes. If a selected display becomes the main display, Sidefade restores its automatic brightness setting before using it as the source.
- Disable MonitorControl’s brightness syncing (or quit it) while Sidefade syncs your displays. Sidefade can interpret brightness changes from another app as manual adjustments, so two controllers can overwrite each other’s changes.

The menu reports the current match or a native-control error. Brightness control uses Apple's private DisplayServices API, rather than DDC or a software overlay. Matching native brightness percentages is not a measurement of equal physical luminance; use the same display preset and matching True Tone settings for a closer visual match. Different panels, HDR content, and presets can still affect perceived brightness.

Sidefade saves each synced display’s original sensor setting atomically in `~/Library/Application Support/Sidefade/brightness-recovery.json` before changes. Relaunching with sync enabled keeps those original settings available. Turning sync off or using `--restore` restores them. Unplugged displays retain a pending recovery entry until they are available again. A force quit cannot restore sensor settings immediately.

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

Keep the app in a stable location such as Applications before enabling auto-start. Launch at login starts the menu bar utility and resumes brightness syncing according to its saved setting; it does not automatically turn a display off. The app uses Apple’s ServiceManagement API, without a custom daemon or LaunchAgent.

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

The optional two-display hardware check verifies manual syncing between the main display and one synced non-primary external display while Sidefade is running. It briefly changes the synced display’s brightness by five percentage points, checks that both displays match, then restores the main display’s starting value and checks that the synced display follows. This test changes real display brightness.

```sh
CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-module-cache" swift run --disable-sandbox --cache-path "$PWD/.build/cache" --config-path "$PWD/.build/config" --security-path "$PWD/.build/security" BrightnessLiveChecks
```

## Behavior and recovery

Sidefade uses `SLSConfigureDisplayEnabled` / `CGSConfigureDisplayEnabled`, resolved at runtime from Apple’s private SkyLight framework. It disables the selected display in the desktop configuration; it does not draw a black overlay or promise that all monitor electronics are electrically powered off. Physical panel sleep behavior must be checked on the connected hardware. Private API availability alone does not prove switching works.

macOS may move windows to other active displays when the shortcut display disconnects. Sidefade saves display origins and restores their arrangement when the same set of displays returns. macOS manages resolution, rotation, and individual app windows. If the desk setup changes while the display is off, the saved arrangement is skipped.

Display connection changes apply only to the current login session, never to the permanent display arrangement. Before switching, Sidefade atomically saves a recovery record in `~/Library/Application Support/Sidefade/recovery.json`. It checks that switching took effect, rolls back failures, restores on normal quit, and checks whether the shortcut display needs to be restored after sleep or if all the displays that were left on disconnect. Reopening after a crash also attempts restoration. After a force quit, reopen the app or use `--restore`.

If macOS rejects restoration, check the display cable and retry. Unplugging/replugging the display or logging out/restarting is a fallback. The app preserves the recovery record when restoration fails.

Private macOS APIs can change with system updates.

## Inspiration

Sidefade takes inspiration from Lunar’s display switching and MonitorControl’s brightness controls. [Lunar](https://github.com/alin23/Lunar) · [MonitorControl](https://github.com/MonitorControl/MonitorControl)

## Implementation references

- [Display configuration in displayplacer](https://github.com/jakehilborn/displayplacer/blob/master/src/DisplayPlacer.c)
- [Native brightness control in MonitorControl](https://github.com/MonitorControl/MonitorControl/blob/main/MonitorControl/Model/AppleDisplay.swift)
- [DisplayServices declarations in Lunar](https://github.com/alin23/Lunar/blob/master/Lunar/DDC/Lunar-Bridging-Header.h)

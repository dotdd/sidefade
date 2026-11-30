# Sidefade

A macOS menu bar app that syncs brightness between your displays and switches off a secondary external display with a shortcut.

## Install

Download `Sidefade.zip` from [GitHub Releases](https://github.com/dotdd/sidefade/releases), unzip it, and move Sidefade.app to Applications. The download is built for Apple silicon and is ad hoc signed. You can also build the app from source using the instructions below.

## Updates

Choose **Check for Updates…** from the menu bar to check for a release. Turn on **Automatically Install Updates** to check in the background and install a downloaded update when you quit Sidefade. Automatic updates are off by default.

The first version with in-app updates is 0.6.0. Install it once from GitHub Releases to enable future updates. Sidefade uses Sparkle to verify the signed update feed and downloads. [Sparkle](https://sparkle-project.org/)

## Use

1. Open Sidefade.app.
2. Click its display icon in the menu bar. Sidefade automatically selects a single secondary external display. If you have more than one, choose a display in **Target Display**.
3. Press **Control–Command–B** to switch that display off. Press it again to bring the display back.
4. **Control–Command–R**, **Restore Display**, or quitting the app also restores it.

The main display and built-in displays are protected. Sidefade refuses to switch off the last active screen or operate on a mirrored setup. It remembers your choice by display UUID, so it can distinguish displays with the same name. Both landscape and portrait displays are eligible.

Display names come from macOS MonitorPanel, matching the numbered names in **System Settings → Displays**. AppKit's `NSScreen.localizedName` is used only if MonitorPanel is unavailable. All selection, brightness control, and recovery continue to use display IDs and UUIDs rather than names.

## Brightness sync

**Sync Brightness to Main Display** is enabled by default. The selected display follows the main display's native brightness, including changes made by its light sensor, brightness keys, or System Settings. Manual changes on either display synchronize both. Turn the checkbox off to use independent brightness again.

- Leave **Automatically adjust brightness** enabled on the main display if you want both screens to follow its sensor. Automatic changes always follow the main display. Once a match is confirmed, a new brightness value on the sensor-disabled follower is treated as a manual adjustment and forwarded to the main display. A change to the main display takes priority if both values change together. Sidefade keeps the main sensor enabled as configured by macOS; manual adjustments use the native brightness API just as other brightness controls do.
- Sidefade temporarily disables the follower's automatic brightness so its own sensor cannot compete. It restores the original setting when sync is disabled or the app quits. It leaves brightness at the last matched level when syncing stops; the restored sensor may then adjust it.
- Native brightness values are compared every 0.1 seconds. Changes sent to the follower are eased at up to 50 updates per second, with a 70ms response time, so it transitions continuously rather than jumping between sampled values. Primary input continues through the native brightness path. Moving goals retarget the same transition, and transitions stop when settled, sync is disabled, the display configuration changes, or the system sleeps. The app uses the regular brightness setter: Apple's private smooth setter returned success but incorrectly set a Studio Display XDR to full brightness during a hardware check. Readbacks confirm a previous write before changes on the follower can be forwarded, preventing feedback and avoiding redundant writes when values match within 0.2 percentage points. Continued slider drags and delayed acknowledgements are handled separately from automatic source changes, with a three-second acknowledgement window. Sidefade cannot distinguish a user adjustment from a brightness change made by another app, so competing controllers should not manage brightness synchronization.
- Sync pauses while Sidefade has a display off or is switching displays, and during system sleep. It resumes after restoration. Changing which screen is primary restores the former follower's sensor before using it as the source.
- Disable MonitorControl's brightness syncing (or quit it) while Sidefade manages this pair. Two controllers can overwrite each other's changes. Sidefade does not change MonitorControl's settings.

The menu reports the current match or a native-control error. Brightness control uses Apple's private DisplayServices API, rather than DDC or a software overlay. Matching native brightness percentages is not a measurement of equal physical luminance; use the same display preset and matching True Tone settings for a closer visual match. Different panels, HDR content, and presets can still affect perceived brightness.

Original follower sensor settings are saved atomically in `~/Library/Application Support/Sidefade/brightness-recovery.json` before changes. Relaunching with sync enabled resumes without losing the original settings; turning sync off or using `--restore` restores them. Unplugged displays retain a pending recovery entry until they are available again. A force quit cannot restore sensor settings immediately.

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

An optional hardware test verifies manual syncing in both directions against a running Sidefade instance. It briefly changes the secondary display’s brightness by five percentage points, checks that both displays match, then restores the primary’s starting value and checks that the secondary display follows. This test changes real display brightness.

```sh
CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-module-cache" swift run --disable-sandbox --cache-path "$PWD/.build/cache" --config-path "$PWD/.build/config" --security-path "$PWD/.build/security" BrightnessLiveChecks
```

## Behavior and recovery

Sidefade uses `SLSConfigureDisplayEnabled` / `CGSConfigureDisplayEnabled`, resolved at runtime from Apple’s private SkyLight framework. It disables the selected display in the desktop configuration; it does not draw a black overlay or promise that all monitor electronics are electrically powered off. Physical panel sleep behavior must be checked on the connected hardware. Private API availability alone does not prove switching works.

macOS may move windows onto the remaining display when the selected display disconnects. Sidefade saves display origins and restores their arrangement when the same set of displays returns. macOS manages resolution, rotation, and individual app windows. If the desk setup changes while the display is off, the saved arrangement is skipped.

Display connection changes apply only to the current login session, never to the permanent display arrangement. Before switching, Sidefade atomically saves a recovery record in `~/Library/Application Support/Sidefade/recovery.json`. It checks that switching took effect, rolls back failures, restores on normal quit, and attempts restoration after sleep/wake or loss of the other display. Reopening after a crash also attempts restoration. A force quit cannot run the normal cleanup code; reopen the app or use `--restore`.

If macOS rejects restoration, check the display cable and retry. Unplugging/replugging the display or logging out/restarting is a fallback. The app preserves the recovery record when restoration fails.

Private macOS APIs can change with system updates.

## Inspiration

Sidefade was inspired by [Lunar](https://github.com/alin23/Lunar) for turning off a secondary display with a shortcut and by [MonitorControl](https://github.com/MonitorControl/MonitorControl) for syncing brightness across displays.

## Implementation references

- [Display configuration in displayplacer](https://github.com/jakehilborn/displayplacer/blob/master/src/DisplayPlacer.c)
- [Native brightness control in MonitorControl](https://github.com/MonitorControl/MonitorControl/blob/main/MonitorControl/Model/AppleDisplay.swift)
- [DisplayServices declarations in Lunar](https://github.com/alin23/Lunar/blob/master/Lunar/DDC/Lunar-Bridging-Header.h)

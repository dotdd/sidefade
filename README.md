# Sidefade

A macOS menu bar app that syncs brightness between your displays and switches off a secondary external display with a shortcut.

## Install

Download `Sidefade.zip` from [GitHub Releases](https://github.com/dotdd/sidefade/releases), unzip it, and move Sidefade.app to Applications. The download is built for Apple silicon and is ad hoc signed. You can also build the app from source using the instructions below.

## Updates

Choose **Check for Updates…** from the menu bar to check for a release. Turn on **Automatically Install Updates** to check in the background and install a downloaded update when you quit Sidefade. Automatic updates are off by default.

The first version with in-app updates is 0.6.0. Install it once from GitHub Releases to enable future updates. Sidefade uses Sparkle to verify the signed update feed and downloads. [Sparkle](https://sparkle-project.org/)

## Use

1. Open Sidefade.app.
2. Open **Shortcut Display** in the menu bar to choose which screen the on/off shortcut controls. Sidefade automatically selects it when there is only one secondary external display.
3. Press **Control–Command–B** to switch that display off. Press it again to bring the display back.
4. **Control–Command–R**, **Restore Display**, or quitting the app also restores it.

The main display and built-in displays are protected. Sidefade refuses to switch off the last active screen or operate on a mirrored setup. It remembers your choice by display UUID, so it can distinguish displays with the same name. Both landscape and portrait displays are eligible.

Display names come from macOS MonitorPanel, matching the numbered names in **System Settings → Displays**. AppKit's `NSScreen.localizedName` is used only if MonitorPanel is unavailable. All selection, brightness control, and recovery continue to use display IDs and UUIDs rather than names.

## Brightness sync

Use **Brightness Sync Displays** to select the secondary external displays that should follow the main display’s brightness. You can choose several, independently of **Shortcut Display**. **Sync Brightness to Main Display** turns syncing for your selection on or off. On a new setup with one secondary display, Sidefade selects it automatically. When upgrading from an earlier version, Sidefade carries over your saved display choice.

- Leave **Automatically adjust brightness** enabled on the main display if you want the selected displays to follow its sensor. Manual changes on a selected display also sync to the main display and the rest of the group. A change to the main display takes priority when it happens at the same time.
- Sidefade temporarily disables automatic brightness on each selected display. It restores a display’s original setting when you deselect it, disable syncing, or quit the app.
- Native brightness values are compared every 0.1 seconds. Changes sent to the follower are eased at up to 50 updates per second, with a 70ms response time, so it transitions continuously rather than jumping between sampled values. Primary input continues through the native brightness path. Moving goals retarget the same transition, and transitions stop when settled, sync is disabled, the display configuration changes, or the system sleeps. The app uses the regular brightness setter: Apple's private smooth setter returned success but incorrectly set a Studio Display XDR to full brightness during a hardware check. Readbacks confirm a previous write before changes on the follower can be forwarded, preventing feedback and avoiding redundant writes when values match within 0.2 percentage points. Continued slider drags and delayed acknowledgements are handled separately from automatic source changes, with a three-second acknowledgement window. Sidefade cannot distinguish a user adjustment from a brightness change made by another app, so competing controllers should not manage brightness synchronization.
- The remaining selected displays keep syncing while the shortcut display is off. Sync pauses briefly while Sidefade switches displays and resumes after the change. During sleep, sync pauses until the Mac wakes. If a selected display becomes the main display, Sidefade restores its automatic brightness setting before using it as the source.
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

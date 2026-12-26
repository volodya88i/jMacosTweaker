# Gliese

A native macOS menu bar utility that tells you why your Mac is hot, loud or running out of battery, and lets you do something
about it: fans, charging and hidden settings. Light on the machine, and designed to fail safe.

Up to version 0.3.4 it was called jMacosTweaker. The installer replaces the old copy and your settings stay.

![Overview](screenshots/dashboard.png)

| Tweaks | Fans | Menu bar |
| --- | --- | --- |
| ![Tweaks](screenshots/tweaks.png) | ![Fans](screenshots/fans.png) | ![Menu bar popover](screenshots/popover.png) |

![Scenarios](screenshots/scenarios.png)

![Sensors](screenshots/sensors.png)

> **Status: early.** Monitoring works. Fan control is verified on one Mac. Charge limits below 80% are new and hardly tested.
> Control is **off by default** on any Mac and macOS version not listed in [Compatibility](#compatibility).

## What it does

- **Why is it hot?** One sentence names the app, or the work of macOS, that warms the Mac, with its watts and what you can do
  about it. The history keeps temperature, fans and the busiest app for up to 30 days, on your Mac only.
- **Menu bar modules:** CPU, Memory, GPU, Temperature, Fans, Battery, Power, Network and Disk. Each is independent. A module you turn
  off has no menu bar item and is not polled. Styles: text, icon and value, mini bar, sparkline, mini gauge.
- **Sensors:** temperatures, voltages and currents, grouped and searchable, with minimum, average and maximum.
- **Load:** per-core CPU with P-cores and E-cores labeled, memory breakdown and pressure, GPU utilization, average frequencies, network and disk speed,
  and what each app uses of CPU, GPU, memory and power, its helpers counted in. All of it is sampled only while visible or enabled.
- **Battery and power:** charge, health, cycles, and how power splits between adapter, system and battery, updated every
  second. Devices the Mac is powering, such as a charging phone, are listed with their draw.
- **Fans (needs helper):** Auto, a fixed speed, your own curves, or Max. Curves follow a sensor you choose, skip short
  temperature spikes (Response: 3, 10 or 30 s), never go below a macOS minimum, let macOS stop the fans where they lie at 0%, and can be saved, imported and exported.
  The menu bar popover switches modes and saved curves.
- **Charge limit:** 80, 85, 90, 95 or 100%, using the macOS setting. Charging stops at the limit and the Mac runs from the
  adapter, without using the battery. Needs no helper. With the helper, macOS 27 also holds limits from 50%. See
  [Known limitations](#known-limitations).
- **Pause Charging (needs helper):** stop taking charge for a while, for example for an hour or until the battery is at
  50%, when the macOS limit does not hold. The Mac runs from its battery during the pause, so the level goes down.
  Charging comes back at the chosen time or level, at 20% at the latest, before sleep and after a day at most.
- **Scenarios:** settings that switch by themselves while something is true: an app is open or in front, the Mac runs from its
  battery or the adapter, an external display is connected, or it is a certain time of day. A scenario can set the fans,
  keep the Mac awake and change the energy mode. Your own settings stay as they are and count again when it ends.
- **Tweaks:** 39 macOS settings, many of them hidden, for the Dock, Finder, windows, keyboard and screenshots, each with the
  Terminal command behind it and a way back to exactly what you had. Also Keep Awake, Energy Mode (needs helper), efficiency cores
  only for chosen apps, Touch ID for sudo, and small repairs such as flushing the DNS cache.
- **Appearance:** a native macOS look in light and dark, a darker choice with a near-black background,
  Liquid Glass on macOS 26 and later, and a graph color that follows the system accent color or one you choose.

No telemetry. No network requests, except an optional update check: off by default, it reads the latest version number
from this repository's GitHub releases once a day and shows a notice in the window. It sends nothing about your Mac, and
never downloads or installs anything.

## Requirements

- macOS 14 or later. Developed on Apple Silicon. Intel builds, but is untested.
- To build: Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

## Download

Download the `.dmg` from the [Releases](https://github.com/volodya88i/Gliese/releases) page. Before you open it, check
that it is the file from that page. This must print the SHA-256 shown there:

```bash
shasum -a 256 ~/Downloads/Gliese-*.dmg
```

**Everything in one step (recommended).** Double-click **Install Gliese.command**. It copies the app to
Applications, installs the [helper](#the-privileged-helper) that fan control needs, and opens the app. Terminal asks for
your password once, for `sudo`; the app itself never asks for it. To update, run the installer from the new image again.

The image is not notarized, so macOS stops the installer the first time. If you trust the download:

1. Double-click the installer, and click **Done** in the warning. Do not move it to the Trash.
2. Open **System Settings > Privacy & Security**, scroll down to **Security** and click **Open Anyway**.
3. Confirm with your password.

If that does not help, **Install.txt** on the image has one Terminal command that does the same as the installer. Recent
versions of macOS may warn when you paste a command into Terminal. Read it first, as you should with any command.

**Monitoring only.**

1. Drag **Gliese** to **Applications**.
2. This build is not notarized, so macOS blocks it at first. If you trust the download, run:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Gliese.app
   ```

   If it says `Permission denied`, the helper was installed before. Put `sudo` in front of the command.

3. Open the app. It lives in the menu bar and has no Dock icon.

Monitoring and the charge limit work right away. To add the helper later, use **Install Helper…** in Settings.

## Build and run

You can also build it yourself:

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project Gliese.xcodeproj -scheme Gliese -configuration Release -derivedDataPath build/dd build
open build/dd/Build/Products/Release/Gliese.app
```

Signing is ad-hoc by default, so no Apple account is needed. To use your own certificate, see `Config/Signing.xcconfig`.

### Unsigned builds and Gatekeeper

Release disk images are ad-hoc signed and not notarized, because this project has no paid Apple Developer account. macOS
blocks a downloaded copy until you allow it or remove its quarantine flag, as shown under [Download](#download). Opening it
with a right-click no longer gets around this since macOS 15.

## The privileged helper

Monitoring and the charge limit need no special access. Fan control changes hardware settings, which requires root, so
it goes through a small daemon that you install yourself. **The app never asks for your password.**

The easiest way is **Install Helper…** in Settings, or on the Fans page. macOS asks for an administrator password in its
own dialog, and the app runs the same install script as below. Before it does, the app checks that its own signature,
scripts included, is intact. The same place has **Update Helper…** after an update and **Remove Helper…**.

Or run the script yourself in Terminal:

```bash
sudo tools/install_helper.sh build/dd/Build/Products/Release/Gliese.app
```

| Installed | Where |
| --- | --- |
| The app, owned by root | `/Applications/Gliese.app` |
| The daemon | `/Library/PrivilegedHelperTools/com.jmacostweaker.helper` |
| Its launch configuration | `/Library/LaunchDaemons/com.jmacostweaker.helper.plist` |
| The pinned code hash, restore record and charge policy | `/Library/Application Support/jMacosTweaker/` |

Update the helper after every rebuild or update. The helper only accepts the exact build it pinned, and the app tells you
when this is needed.

## Safety model

The app may only leave the system as safe as the default, or safer. Full details are in [SAFETY.md](SAFETY.md).

- The helper's API is a short list of operations, with no call that takes a key. It can only write a whitelisted set of
  fan and charge keys.
- If the app quits, crashes or hangs, or the Mac sleeps, or a sensor fails, or a write fails, fans return to system
  control.
- A thermal supervisor acts on heat that lasts 10 s, or at once on a critical reading, and raises a curve in steps up to
  its own top point, never past it. You can move its limits or turn it off on the Fans page. Either way, fans go back to
  macOS if the CPU or GPU holds 110 °C.
- No curve or Fixed speed can cool less than macOS does: the helper raises it to a floor that follows the hottest CPU
  or GPU, and the curve editor shows that floor as a shaded zone.
- Fan speeds are clamped to the limits the hardware reports. Every write is read back.
- Charging is never inhibited at or below 20%, or when battery state is unreadable.
- Changes are journaled before they are made, so they can be undone after a crash.
- If another tool that writes the same settings is running, control stays off and the app names the tool.

**Known weakness:** without a Developer ID, the helper cannot check a developer signature. It relies on a pinned code
hash and a root-owned install path instead. See [SAFETY.md](SAFETY.md#known-weaknesses).

## Compatibility

Only what has actually been checked is listed here.

| Mac | macOS | Monitoring | Fan control | Charge limit | Pause Charging |
| --- | --- | --- | --- | --- | --- |
| MacBook Pro, M4 Pro (Mac16,8) | 27.2 and a beta of 27.3 | Works, including adapter figures | Works: both fans, Fixed speed and curves. Sleep and the thermal override not yet checked on hardware | Works through the macOS setting: 80 to 100%, holding on the adapter | The key it uses was tested by hand: it sets the adapter aside within about 3 s and brings it back within seconds. The feature itself is new |

Sensor names come from observation, not from Apple. On the Mac above, groups were found by watching which sensors respond to CPU
and GPU load. For other chips from M1 to M6 they come from load tests published by other projects and are not checked here. The
raw key stays visible in each name.

## Known limitations

- Manual control takes about 5 seconds to start, because the hardware refuses it until the fans have spun up.
- The lowest manual speed is the hardware minimum (2,317 rpm on the tested Mac). Only macOS can stop the fans: in Auto, or
  where a custom curve lies at 0%, which hands them to macOS up to that temperature.
- Sensors cannot be tied to individual CPU cores. A load test could not establish the mapping, so the app shows cluster
  averages and hottest values instead.
- Charge limits below 80% need macOS 27 and the helper, which changes the number in macOS's own setting. macOS does not offer
  this, so an update can end it. The app shows whether macOS holds the limit. The battery drains to a lower limit first,
  System Settings may show another number, and macOS charges to 100% about every three weeks.
- The charge keys in older material do not exist on the tested Mac, and the one writable key (`CHIE`) cuts the adapter, so the
  battery would drain rather than hold. Heat protection and top up are not offered for that reason. That draining is what
  Pause Charging uses on purpose.
- On a macOS version without a built-in charge limit, no limit is offered. Keys for older Macs have not been tested, so
  they are not used. [Reports](https://github.com/volodya88i/Gliese/issues) from owners of those Macs are welcome.
- The charge limit uses a private macOS interface, which an update could change. The control then disappears, and the
  setting in System Settings keeps working.
- Discharge to limit on adapter is not offered, because no key for it has been verified.
- How charge inhibition behaves across shutdown is unknown.
- No sensor could be verified as ambient. Macs that report an estimate show it in the full sensor list.
- Accessory power is verified with one iPhone on one port. Drives, hubs and docks have not been tried, and a device that
  does not report its power gets no row.
- What apps use is read without root, so the work of macOS's own background services is missing from the table. Watts per app
  are the energy the kernel counts plus a share of the GPU's power, not a measurement at the plug.
- After a restart, fan control can take a little while to become available, because macOS starts the helper along with
  its other daemons. Fans stay under system control until then.
- VoiceOver and the helper refusing a wrong client have not been checked on hardware.

## Removing leftovers from other tools

Deleting a fan or battery app does not remove its background helper. That helper runs as root and can write the same
settings even with the app gone, so Gliese may warn about it or keep fan control off.

If you still have the other app, use its own uninstaller first. Otherwise, remove the helper with these commands, using the
label from the table:

```bash
LABEL=com.crystalidea.macsfancontrol.smcwrite
sudo launchctl bootout system/$LABEL
sudo rm /Library/LaunchDaemons/$LABEL.plist
sudo rm /Library/PrivilegedHelperTools/$LABEL
```

| Tool | Label |
| --- | --- |
| Macs Fan Control | `com.crystalidea.macsfancontrol.smcwrite` |
| AlDente Pro | `com.apphousekitchen.aldente-pro.helper` |

`bootout` reports an error if the helper is not loaded, which is fine. Run the `rm` lines anyway. Then reopen Gliese.
Restart the Mac if fans or charging do not return to normal. These paths were seen on one Mac and can differ between
versions of those tools, so check that a path exists if a command cannot find it.

## Restore and uninstall

**Restore System Defaults** is in the toolbar of every page of the window, and at the bottom of each menu bar popover. To
remove everything:

1. On the Tweaks page, use the **Undo … Changes** button if you want your old macOS settings back. Removing the app does
   not do that.
2. In Settings, under Privileged Helper, choose **Remove Helper…**. Fans and charging go back to macOS first.
3. Quit Gliese and move it from Applications to the Trash.

Or do steps 2 and 3 with one command, which also works when the app is already in the Trash:

```bash
sudo "/Library/Application Support/jMacosTweaker/uninstall_helper.sh" --remove-app
```

## FAQ

**Why is fan control grayed out?** The app says why on the Fans page. Usually the helper is not installed, another fan
tool is running, or control has not been verified on your Mac and macOS version.

**Why do my fans read 0 rpm?** macOS can stop the fans completely at low load.

**Why does macOS stop charging below my limit?** Optimized Battery Charging and the limit in System Settings work on
their own, and can stop charging first.

**Is it safe?** It is designed to fail safe, and that design is tested against simulated hardware. Nothing can
guarantee safety on undocumented hardware interfaces. You use it at your own risk, as the license states.

## License

Gliese Noncommercial License, see [LICENSE](LICENSE). You can use Gliese for free, including at work, read and change its
code, and share your own version. Your version must be free, have public source code, credit "Gliese by Vladimir" with a
link to this page, and carry its own name. Selling it, or making it part of something paid, is not allowed.

This is source-available, not open source by the OSI definition, because of the ban on selling. Versions up to 0.4.0 came
under the MIT License with the Commons Clause, and copies received that way keep those terms.

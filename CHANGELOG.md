# Changelog

## 0.4.1 - 2026-12-26

- **New license: free, but not for sale.** You can use, change and share Gliese. A version you share must be free, with public
  source code, credit to the author and its own name. Versions up to 0.4.0 keep the terms they came with.
- The links in the app and the update check use the new address on GitHub, volodya88i/Gliese.
- The sources of the sensor table are named in `THIRD_PARTY_NOTICES.md`.

## 0.4.0 - 2026-12-25

**jMacosTweaker is now called Gliese.** It is the same app. The installer replaces the old copy in Applications, and settings,
history, curves and scenarios stay. Turn "Open at login" on again if Gliese does not open by itself after a restart. The
folders the app uses keep the old name. The page on GitHub has moved too, and old links lead to the new one.

New
- **Why is my Mac hot?** Overview and every menu bar popover now begin with an answer in plain words, such as "Warm because of
  Xcode", with its watts, for how long, and what you can do about it. It also knows charging, the fan mode you chose, and
  work of macOS itself such as indexing files.
- **History.** Temperature, fans and the app that used the most power, minute by minute for up to 30 days, with sleep,
  scenarios and overheat protection marked. Point at the chart to see what happened. "Used the Most Energy" adds up watt-hours
  per app. It stays on your Mac, and Settings has how long to keep it, Off and Delete.
- **Apps instead of processes.** Performance has one table with CPU, GPU, memory and power per app, all of its helpers counted
  in. Click a column to sort by it, right-click an app to quit it. The popovers show the largest users of what they are about.
- **Charge limits from 50%** on macOS 27, with the helper. macOS itself holds the limit, as it does at 80%. Needs trying out on
  more Macs. The battery drains to a lower limit first, and macOS still charges to 100% about every three weeks.
- **Free disk space** in the Disk popover and on Performance, and a Power popover of its own.
- **More Macs.** CPU and GPU sensors are known per chip, from M1 to M6, with super cores by name. Desktop Macs show their power
  use. Only an M4 Pro could be tested; a Mac the app does not know says what is missing.

Look and movement
- **The app moves.** Pages come in card by card, from below or above depending on where you were. Graphs glide to each new
  reading, digits roll, bars fill up, the outline of the fan mode slides to the one you choose, and one curve bends into the
  next. A fan icon turns as fast as its fan, and arrows show which way power flows and how much. Nothing waits for an
  animation, none of it runs while only the menu bar items show, and Reduce Motion in System Settings turns it all off.
- Overview starts with the fans and ends with the history and "Used the Most Energy". The menu bar popover ends with "Using the
  most power".
- The OLED appearance is gone. Darker stays, beside System, Light and Dark, and replaces it for anyone who had chosen it.
- The title bar no longer flashes gray when Sensors opens, and the temperature chart no longer opens with a blue frame.

Fans and charging
- "Never weaker than macOS" now holds with every Response setting. A hot Mac with short dips in temperature could stay at
  minimum speed before.
- Fans are only controlled while the fastest CPU cores can be read. With one fan on Auto and another controlled, the one on
  Auto speeds up with heat like the rest.
- The CPU temperature follows every performance core. On M4 Pro one of the two groups was left out before. Averages use real
  readings only, so they read several degrees lower: look at a curve that follows an average once more.
- Overheat protection lets go when what set it off has cooled down, and one stray reading no longer sends fans to the top. M4
  Max has limits of its own, not tested on one yet.
- Changing Response, sensor or curve no longer stops or jolts the fans, and "Fast" really is faster.
- The curve editor works with the keyboard and VoiceOver.
- If the hardware refuses control, the helper tries again after 1, 5 and 15 minutes. A fan that stands still although it should
  turn goes back to macOS. Sleep and quitting wait for a hand-back that is still on its way, and a helper that hangs is
  restarted, which gives the fans back.
- TG Pro, Vorssaint, batt, BatFi, Battery Toolkit and battery are recognized as tools that control the same hardware. Stats,
  iStat Menus and Sensei get a notice. A fan another program holds is left alone.
- A pause of charging that has no effect ends and says so. With several users logged in, only the one at the screen can
  change fans, charging or energy mode.
- What you choose while the helper does not answer is sent later instead of being lost.

Tweaks, scenarios and settings
- Undoing a tweak gives back exactly what was there before, also when you had set the value yourself.
- Scenarios start for menu bar apps too, and an energy mode that failed is tried again.
- Alerts and the fan switch by power source keep working while the display is off. "Charge limit reached" comes once each time.
- Importing settings checks the file, asks first, says what is replaced and can be undone for 30 days.
- "Efficiency cores only" covers processes that run from system frameworks, such as Safari's web pages.
- Touch ID for sudo: you paste one command into Terminal, which the Tweaks page copies for you.
- Opening a second copy of the app brings the running one forward.
- Many small repairs in the menu bar items, their order, the popover and VoiceOver.

Installing
- Nothing from the app's environment or your own folders is used as root any more, and only the build that asked for it can be
  installed, also from Terminal and from the disk image.
- An update that fails puts the previous version back. Remove Helper stops if fans and charging are not confirmed to be back to
  normal, and offers Remove Anyway.
- The uninstaller is also in /Library/Application Support/jMacosTweaker/, so it still works after the app went to the Trash.
- Releases come with a SHA-256 file, and Install.txt starts with how to check the download.
- Test installs from version 0.3.1 or earlier have to be allowed again.

## 0.3.4 - 2026-12-23

- **Quieter title bar buttons.** The sidebar button is round and as large as the one for restoring defaults; it was small and
  nearly square. Both have an almost clear background that shows only under the pointer.
- A search on Sensors that finds nothing no longer leaves the note about sensor groups at the top.

## 0.3.3 - 2026-12-23

- **Scenarios**, a new page. While something is true, such as an app being open or in front, the Mac running from its
  battery, an external display being connected, or a time of day, a scenario sets the fans, keeps the Mac awake or changes
  the energy mode. Your own settings are not touched and count again when it ends. A change by hand wins until then, and
  quitting the app puts the energy mode back. Fans and energy modes need the helper.
- **Two darker appearances**, in Settings, Appearance. Darker has a near-black background. OLED is black throughout, in the
  window, the sidebar and the menu bar popovers. System, Light and Dark look as before.
- **The sidebar folds away**, with the button beside the window buttons, View > Toggle Sidebar or Control-Command-S. The
  button stays in one place. A window that gets too narrow folds the sidebar by itself and brings it back when there is
  room again; opening it in a narrow window widens the window. The choice is kept for the next start.
- **The window can no longer be made too small.** Its minimum size was lost as soon as it opened, so a narrow window cut
  off the sidebar and the right edge. It now stops at 520 × 520 points, and the sidebar needs 761.
- **Cards fill the row.** The CPU, GPU, Memory and Power cards on Overview are four in a row or two and two, never with a
  gap at the end or one card alone. In a narrow window the cards on Performance, Battery and Tweaks and the fan modes move
  below each other instead of cutting off their text, and glide to their new places.
- **Even stripes on Sensors.** Every group is one card with rounded corners only at its ends, and nothing is striped below
  the last row. The column titles stay in view in every group while scrolling. Readings in watts now line up with the others.
- **Curves can follow the average of the P-cores**, beside the hottest sensor, CPU, GPU, SSD and battery. While the P-cores
  are powered down, the CPU average stands in. The helper has to be updated for this version.
- Tweaks opens about twice as fast.

## 0.3.2 - 2026-12-23

- **Fans can stop with a custom curve.** Where the curve lies at 0%, macOS has the fans, as in Auto, and turns them off when
  it sees fit. Above that temperature your curve takes over. It gives the fans back after a minute at least 5 °C below, so
  they do not start and stop all the time. Curves that begin at 0% now work this way too; for fans that always turn, raise
  the first point to 1%.
- **The helper keeps up on a busy Mac.** It ran as a background job, which gets the least processor time exactly when the
  Mac is loaded and hot. Now it runs without that limit. With every core taken, a one-second timer ran 5 times in 20 seconds
  before and 20 times after.
- **The fan mode comes back after lost contact.** If the helper did not hear from the app for 20 seconds it handed the fans
  to macOS, and the app went on showing the curve as selected. The app now asks again, at most 3 times in 10 minutes, and
  never after a hand-back for heat or because of another tool. The helper also no longer takes its own hold-up for the app
  going away.
- **Updating keeps a test install.** Installing again used to turn fan control off on Macs that are not on the verified list.
  The permission now stays for the same model and macOS version, and removing the helper takes it away.
- A helper that is slow to answer shows as starting for about a minute before the app suggests installing it again.

## 0.3.1 - 2026-12-22

- Fixed: fans could stay at about 2400 rpm on a cool Mac, in Auto and even with the app gone. The helper unlocks the fans to
  control them and could leave them unlocked, after quick changes of mode or when control ended seconds after it began. It
  now always locks them again, and takes off an unlock left behind by an earlier version as it starts.
- Holding the ruler on a temperature chart takes less processor and graphics time. It no longer redraws the chart, and
  follows the pointer 30 times a second instead of up to 120.

## 0.3.0 - 2026-12-22

Tweaks
- **A new Tweaks page.** 39 settings macOS has but does not show, in seven groups: faster feel, Dock and menu bar, Finder,
  windows and saving, keyboard, screenshots, experimental. Each shows what is really set on this Mac, can show the Terminal command
  behind it, and goes back to exactly what was there before. "Undo Changes" does that for all of them. Only settings
  found in macOS 27.3's own programs are listed; many tweaks passed around online no longer exist.
- **Energy Mode** for adapter and battery: Auto, Low or High, the same setting as in System Settings. Needs the helper.
- **Efficiency cores only** (experimental): keeps chosen apps and their helper processes off the performance cores. Measured
  on an M4 Pro, four busy processes went from 41% of the P-cores to 1%. Quitting jMacosTweaker gives every app all cores again.
- **Gaps between Dock icons**, small or wide.
- **Keep Awake**, for 30 minutes to 5 hours or until turned off, on the page and in every menu bar popover.
- **Touch ID for sudo**, through the file Apple provides for it. Opens Terminal, because macOS lets only an app it can ask
  about change that file.
- **Maintenance:** turn the display off now, restart the Dock, Finder or menu bar, clear Quick Look previews, flush the DNS cache, rebuild the
  Spotlight index.

Fixes
- After a restart of the Mac, the saved fan mode could stay off while the app showed it as selected: the app asked the
  helper once and gave up after 3 seconds. It now keeps trying for a few minutes, and asks again when the helper restarts.
- Fan modes set per fan were not restored at launch if the shared mode was Auto.
- With "Switch mode by power source", a new choice applied only at the next plug or unplug.
- Cancelling the password dialog of Remove Helper no longer resets the fan mode.
- A module dropped outside the list on the Menu Bar page stayed dimmed.
- Process names were cut at 31 characters.
- "2.317 rpm" and "2.040 MHz" looked like decimals in regions that group digits with a dot. Speeds and frequencies have
  no separator now, and decimals follow the region.

Safety
- Installing from the app trusts nothing by path after the password dialog: root runs a private copy of the script, only if
  its SHA-256 matches, and the script installs only the build that is running.
- The helper could miss that the app had quit if a connection failed at once. Files it writes are private from the start.
- The uninstaller waits for the helper to hand everything back, so its warning is no longer false.

Design and speed
- One color per subject, the same in the sidebar, cards, popovers and the Menu Bar page. Overview and Performance rows
  line up. Overview has a temperature chart. Press and hold any temperature chart to read the time and every temperature at
  that moment. Performance shows load average, thermal state and time since restart.
- Less work per update: process names are looked up for the ten rows shown instead of every process, a small leak of system
  references per sample is gone, and windows no longer redraw their appearance after every settings change. Overall CPU use
  is the same as in 0.2.4 within measuring error: about 0.3% of one core with the window closed.
- The helper protocol is now version 5, so update the helper.

## 0.2.4 - 2026-11-26

- **Overheat protection is adjustable.** A new card on the Fans page sets when it steps fans up (10-second average,
  85 to 105 °C, 100 °C by default) and when it jumps at once (95 to 110 °C, 108 °C by default), and can turn it off
  after a confirmation.
- **Protection stops at the top of your curve.** It no longer sends fans to their maximum: a curve steps up to its own
  highest point and no further, and a Fixed speed is its own ceiling. Max still means maximum.
- On or off, the last resort stays: if the CPU or GPU averages 110 °C, or the battery 55 °C, for 10 seconds, fans go
  back to macOS control. The macOS minimum also still applies.
- The helper protocol is now version 4, so update the helper.

## 0.2.3 - 2026-11-20

- **New app icon.**
- **Install the helper with one click.** Settings and the Fans page have **Install Helper…**, **Update Helper…** after
  an update, and **Remove Helper…**. macOS asks for an administrator password in its own dialog; the app never sees it.
  The app checks its own signature, scripts included, before anything runs as root. The Terminal command is still there
  under "Use Terminal instead". On a Mac that is not on the verified list, **Install for Testing…** allows control
  anyway, with a warning.
- Fixed: the app quit when changing a Temperature module's "Show above" or color values in the Menu Bar settings
  (owner report: three crashes). Changing a setting while reading another one broke Swift's exclusive access rule.
- **The Menu Bar page is redrawn:** each module has its own color, a one-line summary, and options in evenly spaced
  rows. A row opens and closes with an animation when clicked anywhere, and the arrow sits centered in its own column.
  Drag a module by the handle on the right to change its place in the menu bar.
- Update intervals are 2, 3, 5 or 10 seconds. Saved values move to the nearest one; Battery now defaults to 10 s.
- Clearer helper messages that say what to do. The installer refreshes the app's date so Finder and the Dock show a
  new icon instead of a cached one.

## 0.2.2 - 2026-11-18

- **Pause Charging**, on the Battery page and in the Battery popover: stop taking charge for 30 minutes to 4 hours, or
  until the battery is at a chosen level, for when the macOS limit does not hold. The Mac runs from its battery during
  the pause. It ends at the chosen time or level, at 20% at the latest, before sleep, after a day at most, or on Resume,
  and the helper keeps it going with the app closed. Uses `CHIE`, verified on Mac16,8 with macOS 27 only. The helper
  protocol changed, so update the helper with the installer.
- Menu bar popovers: the fan mode switch includes **Custom**, with a **Saved Curves** menu when you have saved curves,
  and the overview and Battery popovers have a **Pause** menu (30 minutes to 4 hours, or until 80, 70, 60 or 50%) and
  **Resume**.
- Fixed: in the Battery popover, the "Charge limit" label wrapped one letter per line.
- Fixed: the charging row in the popover cut its caption short.
- **Short spikes no longer spin fans up.** A new Response setting on the Fans page: Fast (3 s), Normal (10 s, the
  default) or Calm (30 s). A rise must last that long before a curve follows it, and fans speed up more gently.
- **A curve's top point is its ceiling.** The thermal supervisor used to send fans to maximum whenever one sample of the
  hottest core reached 95 °C, which on an M4 Pro happens on any short burst of work. It now acts on 10 s averages at
  100 °C, or on a single reading of 108 °C, and raises fans in steps of 25% rather than straight to maximum.
- **Never weaker than macOS.** Curves and Constant speed are raised to a floor that follows the hottest CPU or GPU,
  whatever sensor the curve follows. The curve editor shows it as "macOS minimum", and points cannot be dragged into it.
- The curve editor is labeled up to 100 °C, with room for a point at 100 °C.
- P-cores and E-cores are labeled on the Performance page and in the CPU popover: two groups with core numbers, the
  group's average, and each core's load on hover. Sensor groups are named P-cores and E-cores.
- Notifications are off by default, and are turned off once on update; turn them back on in Settings.
- Lower CPU use: menu bar text widths are measured once per value, widget content is worked out once per update,
  slower sources share the faster sources' wakeups (5 s becomes 6 s beside 2 s), window pages refresh every 2 s, and the
  window no longer measures the whole page for size limits on every update. With the owner's menu bar, measured on
  Mac16,8: window closed 1.15% to about 0.9% of one core, Performance page 3.4% to 2.0%, Battery page 2.5% to 1.7%.
- **Fan modes are Auto, Fixed, Custom and Max.** The built-in Silent, Balanced and Performance curves are gone in favor
  of your own saved curves. If one was selected, it becomes your Custom curve and a saved curve of the same name; per-fan
  and power-source choices that used one switch to Custom. Constant is now called Fixed.
- The menu bar popover offers Auto, Fixed and Custom. Fixed has a speed slider; Custom has a list of your saved curves.
- Saving, renaming or importing a curve under a name already in use asks before replacing it. Import can also keep both,
  numbering the new one. The Fans page shows which saved curve is running, or that the curve is not saved.
- **Update check**, off by default: Settings > Updates > Check for updates once a day. It reads the latest version number
  from GitHub, shows a notice at the foot of the sidebar when a newer one is out, and links to its release page. It sends
  nothing about your Mac and never downloads or installs anything. With it off, the app makes no network requests.
- The helper protocol is now version 3, so update the helper with the installer.

## 0.2.1 - 2026-11-10

- The window's title bar keeps one height on every page, so the window buttons no longer jump between pages. Restore
  System Defaults is now in the toolbar of every page; page subtitles moved into the pages.
- Icons in colored tiles are centered and evenly sized, in the sidebar and on the Menu Bar page.
- The temperature chart gives each area its own color (CPU orange, GPU purple, SSD teal, battery green) instead of
  dashed lines.
- Faster page switching. The window has one toolbar that pages never change; the Sensors controls moved into the page.
  Cards no longer stretch to fill their row except where a row lines them up, big numbers no longer shrink-to-fit,
  sensor statistics are written once per sample instead of once per sensor, repeated helper and charge limit replies
  no longer redraw the page, and Settings reads the login item state once instead of on every redraw. Measured with
  `--benchmark` (debug builds): Sensors 86 to 125 ms per switch before, 60 to 95 ms after.

## 0.2.0 - 2026-11-09

Design
- A native macOS look throughout: a System Settings style sidebar, grouped forms, cards, and system colors and materials in
  both appearances. Liquid Glass on macOS 26 and later, through stock controls, with the classic look on macOS 14 and 15.
- The menu bar panel is a native popover with fan tiles, a fan mode switch, load tiles and a temperature chart.
- Fan modes are cards with a picture of each curve. The curve editor shows where the temperature is now.
- The Sensors page is a native list with search in the toolbar, a Main and All switch, and a button that resets min and max.
- Temperature and battery bars use state colors: green, then orange, then red. The graph color follows the system accent
  color by default.
- The true black theme and the Instrument style are retired.

Fixes
- Temperatures: placeholder values are filtered out. On Mac16,8, die sensors of a powered-down cluster report fixed
  values instead of a temperature: `Tp1*`/`Tp2*` exactly 40.0, `Tg*` -4.0 to 2.4, `Tp0*` 40.0 to 5.2, and `Ta0*` sit at
  8.3. They showed up as minimums of about 5 °C and as a CPU stuck at exactly 40°. Readings below 10 °C (except the
  battery), exactly 40.0 on a die, many identical die readings, and readings far below their group are rejected.
- Sensors asleep at launch, such as the GPU's on an idle Mac, are no longer missing for the whole session: they join the
  list when they first report a real temperature, in the app and in the helper's thermal supervisor.
- Fan control no longer stops by itself after one slow reply from the helper.
- Dragging on the curve editor no longer picks up a point it passes over.
- Pinning a sensor no longer reads settings while they are being changed.
- The main window shows its section as the title instead of "Untitled".

Safety and security
- The helper hands fans back to macOS if it cannot read any CPU or GPU temperature for 5 s, whatever the mode except Max.
  Before, Constant could keep running with the thermal supervisor blind.
- A curve no longer takes manual control before it has a temperature to follow.
- `install_helper.sh` checks the app on a root-owned copy, verifies the code signature and identifier, and writes the
  LaunchDaemon file itself instead of copying one from a folder the user can write to.
- The helper refuses a pinned hash that is not plain hex, before it becomes part of a code signing requirement.
- Imported or hand-edited settings are brought back into range, so an update interval of 0 cannot make sampling spin.

Install
- The disk image has **Install jMacosTweaker.command**: one double-click copies the app to Applications, installs the
  helper and opens the app. Dragging the app still works for monitoring only.


## 0.1.1 - 2026-11-01

- README: how to remove helpers left behind by other fan and battery tools.
- Fixed: the helper would not load from a downloaded copy if its quarantine flag was still set.

## 0.1.0 - 2026-11-01

First public release.

- Monitoring: CPU, memory, GPU, temperatures, fans, battery and power.
- Independent menu bar modules with styles, thresholds and visibility rules.
- Optional accent color for lines. True black dark theme.
- Fan presets, curve editor and charge limit, enforced by a root helper. Control is off until verified on a given Mac
  and macOS version.
- Live power figures, network and disk speed, top processes, time to charge limit.
- Named fan curves, live module previews on the Widgets page, main menu, settings reset.
- Power drawn by accessories, such as a phone charging from the Mac.
- A choice of sensor for the Temperature module.
- App icon.
- A GitHub link in Settings, under About.
- License changed from MIT to MIT with the Commons Clause, which forbids selling the software.

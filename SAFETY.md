# Safety

The app may only leave the system as safe as the default, or safer. No setting disables these invariants, with one
exception: the owner can turn the thermal supervisor (4) off. A hand-back to macOS at 110 °C (115 °C on an M4 Max) stays on even then.

## Invariants and enforcement

| # | Invariant | Enforcement | Verification |
| --- | --- | --- | --- |
| 1 | Minimal whitelisted API, no raw key write | Closed enum of operations; clamping in the helper | Unit tests, code review |
| 2 | Only the verified app may connect | Audit token, install path, pinned code directory hash | Tests, on-device |
| 3 | Fail safe to system control | Heartbeat, disconnect grace, a watchdog on the control loop, wake handling, boot restore | Chaos tests, on-device |
| 4 | Thermal supervisor overrides everything, unless the owner turns it off; the last-resort hand-back to macOS stays | Runs in the helper, before every write | Unit and chaos tests |
| 5 | Fans stay within hardware min and max; no manual mode without a live controller | Clamp at the writer; mode tied to controller lifetime | Unit tests, on-device |
| 6 | Read-back after each write: next tick for fan targets, battery state for `CHIE`, which does not echo | Bounded retry, then revert and report | Chaos tests, on-device |
| 7 | Restore journal; idempotent, de-duplicated writes | Journal before write | Unit tests, on-device |
| 8 | Charge floor: never inhibit at or below 20%; unreadable state enables charging | State machine guards | Unit tests, on-device |
| 9 | Never touch unrelated keys | Whitelist; a test that fails on any other key | Unit tests, review |
| 10 | Unknown hardware or OS disables the feature | Capability probe at start and after updates | Unit tests |

## Failure modes

| Failure | Response |
| --- | --- |
| App quits, crashes or is killed | XPC disconnect, short grace period, fans return to Auto |
| Helper crashes or restarts | At launch, read the journal and restore system control |
| Helper hangs | After 15 s without a sign of life while something is controlled, it ends itself. launchd restarts it, which restores system control |
| Sleep or wake | Hand back to system before sleep; re-evaluate on wake |
| Control sensor stale, missing or implausible | Return to system control and report |
| The cores that get hottest cannot be read | Control is refused, or ends after 5 s. Only Max goes on, because nothing cools more |
| A fan stands still although it was told to turn | Return to system control after 30 s and report |
| Repeated write or read-back failure | Stop writing, return to system control, report. Tried again after 1, 5 and 15 minutes, then not any more |
| Critical temperature | The supervisor raises fans up to the top of the owner's curve until the Mac has cooled down. At a 10 s average of 110 °C (M4 Max: 115 °C, battery: 55 °C) fans go back to macOS, unless one is at its maximum already: then the others join it |
| Battery state unreadable | Enable charging |
| Another tool writing fan or charge keys | Detected by label and process name, by a fan already in manual mode, and by unexpected read-back; control is refused or stops |
| macOS update changes keys | Probe mismatch; feature becomes read-only with an explanation |
| App rebuilt, hash no longer matches | Connection refused; UI shows the re-pin command |

## Found by on-device testing (2026-11-01, Mac16,8, macOS 27.2)

- Writing the saved mode 3 back did not take effect while `Ftst` was 1, so `F0` stayed manual at minimum speed after the
  app quit. This broke invariant 3 on hardware even though all mock tests passed. Hand-back is now mode 0, then
  `Ftst` back to its saved value.
- `F1Md` fell to 0 after unlocking while the helper believed it held the fan. Held state is now re-read every tick,
  re-asserted a few times, and then control is given up.
- After `Ftst` is set to 1, it reads back late and mode writes are refused for about 3 to 5 s while fans spin up. The
  helper treated that as failure and handed back, so fans stopped. It now retries each tick for up to 15 s.
- A written target could take over 150 ms to read back, which handed back fans that were obeying it. Target read-back
  is now checked on the next tick, with up to 5 consecutive mismatches allowed before control stops.
- `CHIE` does not read back what was written, so a read-back check failed every time and caused a write loop of about 60
  cycles in 19 s during a charge test. Its effect is now checked through battery state instead, within 60 s, and a
  repeated failed request does not retry.
- Each speed change counted as a failed hand-back in the fallback below, which sent fans to maximum while dragging the
  slider. This was a bug in the first version of that fallback, found from the helper's write log. Only real hand-back
  attempts count now, and fans not in manual mode need no write.
- If hand-back fails for 10 ticks, the fan goes to maximum rather than staying low with nothing watching it.

## Charge limit

The control sets the same macOS value as System Settings, through a private client, from the unprivileged app. macOS
enforces it, including its own safety behavior. No SMC key is written. Only values macOS lists can be sent, and each
change is read back. The helper's limit engine stays unused on the tested Mac, since `CHIE` cuts the adapter rather than
holding charge.

### Below 80% (2026-12-25, macOS 27 only, UNVERIFIED on hardware)

macOS holds any limit it finds in its own setting, but its client accepts 80 to 100% only. So the helper first sets 80% the
supported way, then changes just that number, 50 to 79, in the same place, and tells macOS that the setting changed. macOS
stays in charge of the battery the whole time, with its own safety behavior, also while this app or the helper is not running.

| Rule | Enforced by |
| --- | --- |
| One whole number from 50 to 79. No key, no text and no path comes from the request | `ChargeLimitRequest`, `LowChargeLimit.range` |
| Only on macOS 27, and only through the app of the user at the screen | `LowChargeLimit.isSupported`, `ClientID.mayWrite` |
| What was there before is written to disk first, so it can be undone after a crash | `LowChargeLimitControl.apply` |
| A low limit another tool has set is not touched | `LowChargeLimitControl.apply` |
| Removing the helper puts the earlier limit back, or stops and says so | `uninstall_helper.sh`, `testALowChargeLimitIsPutBackFirst` |
| The app says "macOS holds this limit" only after macOS lists it among the limits in force | `EnforcedChargeLimit`, `ChargeLimitStanding` |

If a macOS update changes the format, the limit is not confirmed, the app warns, and the battery charges as macOS decides.
"Restore System Defaults" leaves the limit alone, like the one in System Settings.

## Pause Charging (2026-11-15)

The owner asked for a manual pause as a backup when the macOS limit does not hold. It is the one use of `CHIE` on Mac16,8,
which is now on the verified list for charge control on macOS 27: the adapter is set aside, the Mac runs from its battery,
and writing 0 brings the adapter back. Run by the helper, so it keeps going with the app closed.

| Rule | Where | Test |
| --- | --- | --- |
| Ends at the chosen time or level, whichever is first | `ChargeStateMachine.evaluate` | `testPauseEndsAtTheChosenLevel`, `testPauseEndsAtTheChosenTime` |
| Never below 20%, whatever was asked | Floor check before the pause; level clamped to 20 to 95 | `testPauseNeverRunsBelowTheFloor` |
| Unreadable battery ends it at once | Percent checked first | `testUnreadableBatteryEndsThePauseAtOnce` |
| Never longer than a day, even when only a level is given | `ChargeStateMachine.validated` | `testPauseIsCappedAtADay` |
| No draining while asleep: charging is allowed before sleep and the pause resumes after wake | `ControlCore.willSleep` | `testSleepAllowsChargingAndWakeResumesThePause` |
| Survives a helper restart, with a wall-clock end, and ends no later if the clock is set back | Saved with the charge policy; uptime counts as well | `testPauseSurvivesAHelperRestart`, `testAPauseEndsOnTimeEvenIfTheClockIsSetBack` |
| Restore defaults ends it | `ControlCore.restoreDefaults` | `testRestoreDefaultsEndsThePause` |
| A pause that does not stop charging within 60 s is over. If charging starts again later, the key is written once more | Effect check | `testAPauseThatHasNoEffectIsOver`, `testChargingThatStartsAgainIsStoppedOnceMore` |

Needs on-device verification: a full pause through the app, from start to its time, its level and Resume.

## Force-kill test (2026-11-01, Mac16,8, macOS 27.2)

With both fans held at 2,317 rpm, the app was killed with `SIGKILL`. The helper handed back after 5 s as designed: `F*Md`
went to 0 and `Ftst` to 0, the firmware set `F*Md` to 3 and stopped the fans within 10 s of the kill, and the restore record
was removed.

## Restart test (2026-11-01, Mac16,8, macOS 27.2)

Restarted with Constant active. After boot, `Ftst` was 0, `F*Md` 3, fans stopped and `CHIE` 0. A restore record left over
from shutdown was present at first and was gone within about a minute, without the app doing anything.

Launchd started the helper at 05:34:02, but its listener only came up at 05:34:58, so restoring and accepting connections
took about 56 s at boot. The cause is not confirmed; building the sensor list at start, while system services are still
coming up, is the likely one. The keys were already at rest throughout this test. The sensor list is now built on first
use, after the restore, and the helper logs when it finishes restoring and starts listening.

Macs Fan Control's helper loads at boot, so fan control was correctly blocked when the app reopened at login.

## Review of 2026-11-09

| Finding | Risk | Change |
| --- | --- | --- |
| With Constant or Custom and every temperature unreadable, fans kept their speed and the supervisor saw nothing | Invariants 3 and 4 | Fans return to system control after 5 s without a CPU or GPU reading, unless every policy is Max. `testConstantSpeedReturnsToSystemWhenTemperaturesVanish` |
| A curve entered manual mode before it had a temperature, leaving the fan at the unlock target | Invariant 5 | A curve waits for a reading. `testCurveWithNoReadingYetStaysUnderSystemControl` |
| `install_helper.sh` checked entitlements on the user-writable source before copying it | A swap between check and copy | All checks run on a root-owned staged copy: `codesign --verify --strict --deep`, identifier, hardened runtime on app and helper, no `get-task-allow` |
| The LaunchDaemon plist was copied from the script's folder, which can be user-writable | Root code execution through an edited plist | The script writes the plist itself and lints it |
| The pinned hash went unchecked into `setCodeSigningRequirement` | Requirement injection, if the root-owned pin file were ever wrong | `ClientVerifier` refuses anything but 40 or 64 hex characters. `testMalformedPinIsRefusedBeforeUse` |
| One slow helper reply stopped the app's heartbeat for good | Fans handed back unexpectedly (fails safe, but wrong) | The heartbeat survives up to 6 missed beats |
| Imported settings were not range-checked | An interval of 0 would make sampling spin | `AppSettings.normalized` clamps every number |
| Placeholder temperatures passed the 1 to 130 °C check: 1.5 to 8.3 °C, and exactly 40.0 from every P-cluster sensor while the cluster is powered down | Wrong minimums; worse, a CPU really at 90 °C could read 40.0 to the supervisor | Placeholders are rejected per sample: floor, exact 40.0 on a die, identical die readings, median check |
| Sensors asleep when the list was built, such as the GPU's at idle, were missing for the whole session | The supervisor never saw the GPU | They wait and join when they first report a real value; the helper rebuilds its groups when that happens. Verified on Mac16,8: no exact 40.0 accepted, lowest accepted value 24 °C. The 45 performance core sensors counted then were one of two clusters. Since 2026-12-25 the other, `Tp0*`, counts too, and the SMC's own maximum covers both |

Not changed, and why: `FileStore` sets 0600 after an atomic write, so a journal is briefly world-readable; it holds no
secrets. The native charge limit client leaks one object once per launch through its private `alloc`/`init` path.

## Review of 2026-11-18

| Finding | Risk | Change |
| --- | --- | --- |
| The supervisor acted on single samples at 95 °C, and the hottest P-core on an M4 Pro passes that on short bursts | Fans at maximum many times an hour, ignoring the curve | 10 s averages at 100 °C, critical single sample at 108 °C, steps of 25% instead of a jump to maximum. `SupervisorTests` |
| A curve could be flat at 0% up to 100 °C, or follow a cool sensor such as the SSD while the CPU is hot | Weaker cooling than macOS | The macOS floor, applied in the helper against the hottest CPU or GPU. `testNoRequestIsWeakerThanTheMacOSFloor` |
| A curve's top point was not a ceiling below the supervisor | Fans above what the owner set | Spikes are filtered; the top point holds unless the supervisor engages. `testCurveTopIsTheCeilingBelowTheSupervisor` |

## Installing from the app

**Install Helper…** starts a fixed command as root through `osascript` with `do shell script … with administrator
privileges`, so macOS shows its own password dialog; the app never receives the password. **Remove Helper…**, the command
under "Use Terminal instead" and the installer in the disk image use the same command.

- **Nothing from the caller's environment gets through.** osascript is started with a fixed `PATH` and nothing else, the
  command begins with `/usr/bin/env -i`, and every `bash` runs with `-p`. Both scripts set `PATH` themselves, because `sudo`
  keeps the user's (`RootShellTests`, `testNoToolOrStartupFileOfTheUserRuns`).
- **Nothing is trusted by path.** The dialog can stay open for minutes, and the app may sit in a folder other processes can
  write to. So root copies the app into a private folder, has `codesign` compare the copy with one code hash, and only then
  runs the script inside the copy. That hash covers the scripts and the helper (`InstallCommandTests`).
- **The hash is that of the running code.** The app reads it once at launch and confirms it with the kernel. An app that was
  replaced on disk since, by an update or by another program, is refused with a message (`OwnCodeTests`). The disk image
  passes the hash of the app it was made with.
- **`install_helper.sh`** repeats its checks on a root-owned copy, removes access lists and set-user-ID bits, which no
  signature covers, and moves the finished app into place in one step, never through a link. Then it checks what lies there. If
  anything fails, the previous installation is put back. Something else with the same name is never replaced
  (`InstallScriptTests`).
- **`uninstall_helper.sh`** is also installed in the root-only support folder. If the helper could not confirm that it handed
  everything back, the script stops with status 3, removes nothing and starts the helper again. `--force` removes the helper
  but keeps the restore record, so a helper installed later can still undo it (`UninstallScriptTests`). Moving the app to the
  Trash does not remove the helper.

**What this does not prove.** A build without a Developer ID says nothing about who made it. The pin protects the helper after
a good installation; it does not show that the app you installed was the published one. For that, compare the image with the
SHA-256 on the release page, and with its signature if the release has one (`tools/sign_release.sh`).

A program that already runs as you can still show a password dialog of its own, change what you type or paste in Terminal, or
put a different app in your Applications folder and wait for you to install its helper. It can also start Gliese with
settings of its choice, so every limit that matters for safety is in the helper.

## Tweaks

- The page changes preferences of the current user only, through the same service as `defaults`. The value each preference
  had before is saved before the first change, and undoing restores exactly that (`TweakEngineTests`). Settings managed by a
  configuration profile are left alone.
- **Energy Mode** is the only tweak the helper takes part in. The request is two closed enums. The helper turns them into
  arguments for `/usr/bin/pmset`, run with an empty environment and off the control queue, and reads the result back
  (`EnergyControlTests`).
- The DNS cache and the Spotlight index need root and use fixed commands built into the app, after the macOS password dialog.
- **Touch ID for sudo** adds one line to `/etc/pam.d/sudo_local` and takes only that line out again (`SudoTouchIDTests`).
  macOS guards that folder even from root and refused the command when it ran through the password dialog (2026-12-22). The
  app does not work around this: the user pastes the command into Terminal, where macOS asks for permission. The command holds
  the whole script, so there is no file that another program could swap. A failed write, such as on a full disk, leaves the
  file as it was (`SudoTouchIDCommandTests`).
- **Efficiency cores only** gives the user's own processes the system's background priority with `setpriority`. It is taken
  back when an app leaves the list and when Gliese quits. After a crash of Gliese it stays until the app is
  restarted or taken off the list. Process IDs are looked up by path, or by the path of the app macOS holds responsible for them, right before each change, so a reused one is not touched.
- **Dock gaps** change only the list of Dock tiles, and never write it if it could not be read.
- Nothing here touches System Integrity Protection, Gatekeeper, FileVault or the firewall.

## Network

The app makes one kind of network request, and only with Settings > Updates on (off by default): a GET of
`https://api.github.com/repos/volodya88i/jMacosTweaker/releases/latest` once a day (a failed check again after an hour), from an ephemeral
session with no cookies, cache or credentials. The only header beyond the defaults is `User-Agent: Gliese`. Only
`tag_name`, `draft` and `prerelease` are read; reading stops at 512 KB, and a tag must be one to three plain
numbers (`ReleaseCheckTests`). The release link is built from that number, never taken from the reply. Nothing is
downloaded or installed. The helper makes no network requests.

## Review of 2026-12-22

| Finding | Risk | Change |
| --- | --- | --- |
| `Ftst` could stay at 1 after control ended: a late read-back was recorded as its original value, or an unlock still on its way arrived after the release | Fans at minimum speed for good, louder but never too slow for safety | Always released to 0, written until a pending unlock is over, and checked at helper start. `UnlockLeftOpenTests` |

## Review of 2026-12-23

| Finding | Risk | Change |
| --- | --- | --- |
| The helper ran at background priority | Late control ticks and missed heartbeats while the Mac is hot | `ProcessType` is `Interactive` |
| The helper's own hold-up counted as the app going away | Control lost under load | One 10 s grace after a gap of more than 4 s between ticks, cleared by the next heartbeat. A hung app still loses control after 20 s, or at most 10 s after a hold-up. `BusyMacTests` |
| The test-install flag counted for every macOS version | Unverified writes after a major update | The flag names its model and macOS major version. Installing drops empty flags from 0.3.1 and earlier |

## Known weaknesses

- **Client verification is weaker without a Developer ID.** Ad-hoc signing has no team identity. The helper relies
  on a pinned hash and a root-owned install path. A root attacker defeats this, but one already has full control.
  A user-level process cannot pass the pinned hash check unless it is the pinned binary, and code injection into
  that binary must be blocked by the hardened runtime. This must be tested, not assumed.
- **`auditToken` is not public API on `NSXPCConnection`.** If it goes away, the helper refuses all connections, which
  fails safe. `setCodeSigningRequirement` with the pinned hash is applied as well.
- **Conflict detection only knows listed tools.** Others show up as a fan in manual mode or as read-back mismatches. Both stop
  control. Monitors whose helper always runs (Stats, iStat Menus, Sensei) do not block it.
- **Every rebuild requires re-pinning** by re-running the install script with sudo.
- **Key semantics come from observation.** Apple publishes no SMC documentation, so behavior can change in any update.
- **The charge limit uses a private macOS interface** that an update could change or lock down. Then the control is not
  offered, and the setting in System Settings keeps working.

## Where each invariant is enforced

| # | Code | Tests |
| --- | --- | --- |
| 1 | `HelperXPC`, `ControlWrite`, `ControlCore.validate` | `WhitelistTests`, `ValidationTests` |
| 2 | `ClientVerifier`, `CodeInspector`, `HelperDaemon` | `ClientVerifierTests`. Real connections need on-device verification |
| 3 | `ControlCore` events, `Watchdog`, `HelperDaemon` power and signal handling | `FailSafeTests`, `HandBackTests`, `WatchdogTests`. Real sleep and SIGTERM need on-device verification |
| 4 | `ThermalSupervisor`, `ChipThermals`, `ControlCore.tickFans` | `SupervisorTests`, `ProtectionTests`, `CoverageTests` |
| 5 | `CurveMath.rpm`, `ControlCore.command` | `LimitsAndReadbackTests` |
| 6 | `VerifiedWriter` | `LimitsAndReadbackTests`, `ChargeControlTests` |
| 7 | `RestoreJournal`, `ControlCore.enterManual` | `FailSafeTests`, `testIdenticalTargetsAreNotRewritten` |
| 8 | `ChargeStateMachine`, `ControlCore.applyChargeAction` | `ChargeMachineTests`, `ChargeControlTests` |
| 9 | `KeyWhitelist`, checked again in `RawSMCPort.write` | `WhitelistTests` |
| 10 | `CapabilityProbe` | `CapabilityTests` |

Control stays off unless the model and macOS major version are on the verified list. It holds only what passed an on-device
test: Mac16,8 with macOS 27. A root-owned flag file, created only by `install_helper.sh --allow-unverified-control`, allows
a deliberate test on another Mac. An update to a new macOS major version turns control off again.

The owner can move the CPU and GPU limits (10 s average 85 to 105 °C, critical reading 95 to 110 °C and at least 3 °C
higher) or turn the supervisor off, from the Fans page; turning it off asks first. The helper clamps whatever it
receives. On or off, a last resort that no setting removes hands fans back to macOS when the CPU or GPU averages
110 °C, or the battery 55 °C, for 10 s. It is needed with protection on as well, because since 0.2.4 the supervisor
never raises a curve past its own top point and adds nothing to a Fixed speed (owner's request: protection must not go
to the fans' maximum). It never slows a fan that is at its maximum: then the other fans go to maximum too. Max still means
maximum. The macOS minimum also stays, so a curve is still never weaker than macOS (`ConfigurableProtectionTests`,
`testTwoCriticalReadingsJumpToTheCurveTop`, `testFixedSpeedIsItsOwnCeiling`, `ProtectionTests`).

These numbers are data per chip (`ChipThermals`). Only the M4 Pro was measured, and any chip that is not listed gets its
numbers. An M4 Max has higher ones (110 °C, critical 114 °C, last resort 115 °C), because macOS itself lets it run at 105 to
110 °C under full load. UNVERIFIED on a real M4 Max.

By default, thermal limits are judged on 10 s averages: 100 °C for CPU and GPU, 75 °C for SSD and 50 °C for the battery. Two
CPU or GPU readings in a row at 108 °C or more engage at once and send a curve to its top point. Otherwise the supervisor adds
a quarter of each fan's range to what the curve wants, then another quarter every 5 s, up to the curve's top point, while the
average is at the limit. Once below it, a quarter is taken back every 30 s. It ends when whatever set it off averages below
92 °C (SSD and battery: 10 °C below their limits). The limits are not read from the system, because no readable system
limit was found on this hardware. Until 0.2.2 any single sample at 95 °C sent fans to maximum; on an M4 Pro the hottest
P-core passes that on any short burst of work, so fans went to maximum many times an hour.

No request is weaker than macOS: every curve and Constant speed is raised, in the helper, to a floor that follows the
hottest CPU or GPU temperature (`CurveMath.macOSFloor`: fans at their minimum to 85 °C, 20% at 95 °C, 40% at 100 °C,
70% at 110 °C). Fans under this app never stop, because 0% is the hardware minimum speed. The floor is modeled on the
owner's report that macOS keeps fans below half speed at 100 °C, and is UNVERIFIED against a measured firmware curve:
`tools/probes/fanlog.sh` records one, read-only, for a later revision.

While one fan is controlled and another is on Auto, the fan on Auto gets this floor from the helper on Macs that need `Ftst`,
because that key takes all fans away from macOS.

Short spikes are skipped before a curve sees them: the control temperature rises only once a value has held for the chosen
Response window (3, 10 or 30 s) and falls at once. The floor does not use this filter but the middle value of the last 15 s,
whatever the Response, and the supervisor uses neither.

Discharge on adapter has no verified key. If requested, it behaves as inhibit: charging stops and the battery holds.
The UI does not offer it.

## On-device write policy

No SMC write, helper registration or helper installation happens on the development machine without explicit
approval, stated per step: keys, values, revert path and failsafe. All development before that is mock-backed.

Before any fan test, Macs Fan Control must be quit. Before any charge test, current state is read first, because an
installed charge tool may have changed it in the past.

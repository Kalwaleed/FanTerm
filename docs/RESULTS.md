# Step 1 results (Mac17,10, macOS 27.3)

## Run 1 — 2026-12-17

**Old app, full window (821×403), 60 s:** app 0.948%, its helper 0.000%, WindowServer 4.48% (all apps) of one core.
An 80% reduction thus needs 0.19% or less for the FanTerm window. The first target was 1%, from a less exact measurement.

| Question | Result |
|---|---|
| Does `auto` return mode 0? | Yes. Target 0, speed 0, both fans |
| State after the old app quits | Automatic |
| Write order | Target first. See below |
| Hold, sleep, heat | Not reached |

**SMC behavior found:** in Automatic, a target write is stored but the target reads 0. When the mode becomes
manual, the stored target shows after a short time. Mode first starts with the old stored target.
The first code confirmed the target before the mode change, so it stopped and returned the fans to Automatic.

## Run 2 — 2026-12-17

| Question | Result |
|---|---|
| Does one write of 2500 hold for 10 minutes? | Yes, both fans. Mode and target did not change |
| Change from Automatic to manual | Target reads 0 for about 135 ms, then 2500 |
| Hold through sleep | Not tested. The Mac did not sleep. Test it with the finished app |
| Minimum speed (1350) with a growing CPU load | 96.7 C after 84 s at 12 of 18 threads. Pressure stayed Nominal. The 95 C stop worked |

## Baseline — full CPU load, fans on Automatic, 180 s

macOS let the cores reach 101.3 C, then held 94 to 96.5 C at 3000 to 3400 RPM. Pressure stayed Nominal for the full run.
Automatic increased the fan speed only after about 95 C.

**Conclusion:** 95 C is normal on this Mac. The thermal pressure level did not change in any test, so it cannot be the only
heat rule. A lower limit (Moderate) does not repair this. The helper needs a temperature check.

`TVDM` was never below the hottest of 107 core sensors **under CPU load** (see GPU load below). At full load its mean distance was 1.2 C. At low load on a warm
Mac it read 4.6 to 7.2 C above. Use it as a cheap first check only. Confirm a high value with all core sensors.

| Check interval | CPU of one core (200 s) |
|---|---|
| 1 s | 0.0109% |
| 2 s | 0.0054% |
| 5 s | 0.0023% |
| 10 s | 0.0021% |

The no-window budget is 0.008%.

## GPU load, fans on Automatic, 75 s

The hottest core rose to 90.5 C. `TVDM` read 1.7 to 4.5 C **below** it. This corrects the earlier finding from CPU load.
The helper thus reads all 107 sensors when `TVDM` is 90 C or more, and before each new speed.

## Installed app on the real fans — 2026-12-17

| Test | Result |
|---|---|
| Set 2500 | Target 2500, speeds 2494 and 2488 after 9 s |
| Enter 99999, then 100 | Targets 6250, then 1350 (fans linked) |
| Automatic, quit, `kill -9` the app | Mode 0 on both fans within 1 s |
| Open again, also immediately after quit | 2500 returned |
| App suspended for 8 s | Target 2500 stayed |
| Second client | `busy`, the speed did not change |
| Seven bad commands | All refused |

## CPU of the installed app, fans held at 2500 — 2026-12-17

Percent of one core.

| State | FanTerm | Helper | Macs Fan Control |
|---|---|---|---|
| Window open, 3 runs of 60 s | 0.099 to 0.164 | about 0.007 | 0.948 |
| No window, 13 min while the Mac was in use | about 0.050 | 0.007 | 0.04 (17.7 h) |
| Menu open | not measured | | about 0.7 |

**The target for no window (0.008) is not met.** An 11-minute run was discarded, because the menu was opened during it.

Cause: short bursts of about 0.03 s. FanTerm and an empty toolbar app ran side by side for 9.5 minutes:

| App | CPU time | Bursts |
|---|---|---|
| FanTerm (recorded with `sample` at the same time) | 0.335 s = 0.059% | 8 |
| Empty toolbar app | 0.223 s = 0.039% | 8, in the same 10 s intervals |

The recorded stacks show window server messages in AppKit and SkyLight, and no FanTerm code. Thus a toolbar app cannot
reach 0.008% while the Mac is in use. The recording adds an unknown part of the difference between the two apps.
The 17.7 h figure of the old app includes idle time, so the two no-window figures are not a like-for-like comparison.

## Helper crash and sleep on the real fans — 2026-12-17

| Test | Result |
|---|---|
| `SIGKILL` to the helper | launchd started it again, and its first action was Automatic |
| Set 2500 after the crash | Accepted 13 s after that |
| Sleep, several times in 47 minutes | Both fans manual, target 2500, speeds 2509 and 2496 after the last wake. The helper log shows no new write |
| Start at Login and restart | See the next section |

## Sleep change, Start at Login and restart on the real fans — 2026-12-18

| Test | Result |
|---|---|
| Lid closed for 49 minutes | Automatic before the sleep |
| 236 short maintenance wakes in that time | The helper log shows no speed write |
| Full wake | 2500 set on both fans after 5 s |
| Restart | The helper wrote Automatic after 11 s. The app started by itself after 31 s and set 2500 after 32 s |
| Four minutes later | Both fans manual, target 2500, speeds 2500 and 2501 |

## Helper inside the app bundle — 2026-12-18

A small notarized test app with its own helper, without fan access. macOS 27.3.

| Test | Result |
|---|---|
| Register the helper | macOS waits for the permission in System Settings, then starts it as root |
| launchd `Sockets` in a bundled helper | Works. The helper starts on a connection and exits after 15 s without one |
| Clients: the signed app, an ad hoc copy, another app of the same team, Python | Accepted, refused, refused, refused |
| A program connects, then starts the signed app in the same process and keeps a copy of the socket | **Accepted.** The socket cannot show who sent a command, so this design is not used |
| Replace the helper file with an ad hoc signed file | macOS does not run it (Launch Constraint Violation), and withdraws the permission |
| Put the original file back | The helper needs the permission again |

## XPC instead of the socket — 2026-12-18

The same test app, with `MachServices` and `xpc_connection_set_peer_code_signing_requirement`.

| Test | Result |
|---|---|
| A program sends a command, then becomes the signed app: one time while the helper was not running, 20 times with delays from 0 to 20 ms | No command reached the helper ("Peer Forbidden") |
| An ad hoc copy and another app of the same team | Refused |
| 400 fast reconnects of the signed app | No fault |
| `kill -9` the app | The helper saw the end in less than 1 s |
| Idle exit and start on the next message | Works |

## Installed app with XPC on the real fans — 2026-12-18

| Test | Result |
|---|---|
| Update from build 1 to build 2 by replacing the app | macOS kept the permission for the helper |
| Set 2500 | Both fans manual, target 2500, speeds 2505 and 2503 |
| A program without our signature | Refused, and the speed did not change |

## First real M4, build 3 — 2026-12-19

Mac16,5 (MacBook Pro 16-inch, M4 Max), macOS 27.0.1. The log of a tester. Mode key `F0Md`, switch `Ftst` present, 1350 to 5777 RPM, 146 sensors.

| Speed | Time after the last Automatic | Result |
|---|---|---|
| 3563, the fan check | 4 s | Both fans set after 8.6 s. The check passed |
| The speed after the check | Less than 2 s | **Failed.** macOS did not release the fans in 12 s. Automatic was then refused for `F1Md` (result 0x82), and confirmed 2.2 s later |
| 5777 | 3 s | Set after 12.1 s |
| 5777 | 4 s | Set after 13.1 s, held for 30 s |

Last state: all fans automatic, 0 RPM, 51 C.

**Changes in build 4:** the wait is 30 s, not 12 s. Before the helper takes the fans one more time, it waits until macOS has them.
Mode 0 no longer counts as Automatic on an M4: mode 3 and `Ftst` 0 are necessary. Build 3 did not record mode 0 or 3,
so this log does not prove that macOS took the fans again.

**Not tested yet:** a speed held for longer than 30 s, sleep, high load and the heat limit on a real M4. So Mac16,5 stays beta.

## The same M4, build 4 — 2026-12-19

Two logs of the same tester: the helper log, and a reading each 5 seconds. Times are minutes and seconds from the first line.

| Time | Seen |
|---|---|
| 0:00 to 1:00 | The helper starts and writes nothing. `modes 0 0, switch 0` for the full minute, 77 minutes after the last FanTerm command |
| 2:26 to 4:18 | `modes 0 0, switch 0`. The fans turn at about 1350 and 1458 RPM. FanTerm never sets these targets |
| 2:58 | The fan check sets 3563 in 11.2 s: 10 s is the wait for mode 3 in build 4, so macOS released the fans in 1.2 s |
| 3:01 | Automatic. 60 s later still mode 0, so the fan check failed and no other speed was sent |
| 4:23 to 6:10 | `modes 3 3, switch 0`, target 0, 0 RPM |

**The rule of build 4 was wrong.** It accepted only mode 3 as Automatic. On this Mac, macOS itself uses mode 0 when the fans turn and mode 3 when they stand still.

Time that macOS needed to release the fans:

| The switch was off for | Release |
|---|---|
| Minutes | 1.2 s |
| 3 to 4 s | 12 to 13 s |
| Less than 2 s | More than 12 s. The exact time is not known |
| At the first speed of the day, mode not recorded | 8.6 s |

**Changes in build 5:**

- Automatic is: no fan manual, and `Ftst` 0. The mode can be 0 or 3.
- A new speed waits until 10 s after the last Automatic. The cause of the slow release is not known, and during this wait macOS controls the fans.
- The log of each speed shows the modes and the time since Automatic.
- `fanterm-probe load-test` shows if macOS makes the fans faster under load.

**Load test on Mac17,10**, with simulated fans and the real load: it held the cores at 90 to 95 C for 271 s, and the stop at 95 C worked.

**Not confirmed on the M4:** that macOS makes the fans faster in mode 0 when the Mac is hot. The highest temperature in mode 0 was 69 C.

## The same M4, build 5 — 2026-12-19

Guided by the tester's Claude Code.

| Action | Result |
|---|---|
| 3000, first time | Both fans set after 8.8 s |
| 3000 again, 7.6 s after Automatic | Set after 11.6 s |
| 3000 again, 2.1 s after Automatic | Set after 17.1 s |
| 3000 to 5777 | Set after 0.2 s. Held for 18 s |
| 5777 from Automatic | Set after 9.2 s. Held for 21 s |
| Automatic, four times | No fault. `modes 3 3, switch 0` in the next reading each time |

**The load test of build 5 said PASSED, but that was wrong.** It counted a short peak of 4009 RPM when fan 0 started. The targets stayed at the
minimum (1350 and 1458). It shows only that macOS starts the fans by itself when the Mac is hot. The cores reached 99 C, because the load grew too fast.

**The helper did not run after the update.** FanTerm removed the old registration and registered again 30 ms later. macOS ended the removal after that,
and took the new registration with it. The status still said that the helper was allowed. The next start of FanTerm repaired it.

**Changes in build 6:**

- After an update, FanTerm waits 3 s between the removal and the registration. Then the helper must answer, and FanTerm tries up to three times.
- The load test passes only if every fan turns 300 RPM faster than its minimum for 10 s without a break. The load grows more slowly.

**Load test of build 6 on Mac17,10**, with simulated fans and the real load: 201 s at 90 C or more, highest value 95.1 C.

The update step was tested later, see below.

**Not tested on the M4:** if macOS makes the fans faster than their minimum, a speed held for a long time, sleep, and the heat limit. So Mac16,5 stays beta.

## Build 6 on the Mac17,10 — 2026-12-19

The signed app from the release page, macOS 27.3, real fans.

| Test | Result |
|---|---|
| First start after the removal of build 2 | The helper ran after 1 s. macOS still had the permission |
| Update step, three times, one time with the old helper still running | The new registration came 3.2 s after the removal, and the helper answered each time |
| 2500 at the start of the app | Both fans manual, 2500 and 2519 RPM |
| Quit, two times | Automatic in the reading 1 s later |
| `kill -9` the app | Automatic in the reading 1 s later |
| Full blast | 6249 and 6754 RPM |
| A program without our signature | Refused, and the fans did not change |
| Load test, fans on Automatic | NOT PASSED: 93 s at 90 C or more, highest value 95.7 C |

The update step was started by setting the saved build number back to 5. It was not an update from a real build 5.

**The load test cannot pass on this Mac.** macOS started the fans at 87 C (targets 1350 and 1458, as on the M4), and raised the targets only to
1429 and 1543 near 95 C. In the baseline without a stop, it went to 3000 to 3400 RPM above 95 C. So NOT PASSED with a stop at 95 C proves nothing.

Not repeated with build 6: sleep, the heat limit and the 25-minute hardware test.

## Build 8 on the Mac17,10 — 2026-12-23

The signed and notarized app, macOS 27.3, real fans. Build 8 has the fixes from a review of the source by an outside reader, and from two code reviews after it.
Two scripts ran all steps: they set the saved speed, started the app, read the fans each 20 s, and read the helper log. Three steps needed administrator rights.

| Test | Result |
|---|---|
| Automatic tests (`swift test`), also on GitHub | 129 passed |
| Start from standstill with 2500 saved | Both fans manual at 2500 in less than 1 s |
| 2500 held for 5 minutes, 16 readings | 2491 to 2506 RPM. No cancelled speed |
| Helper CPU in these 5 minutes | 0.0136% of one core. It was 0.005 to 0.010% with build 6: the helper now reads all cores each 30 s and the fans each 10 s |
| Full blast for 100 s | 6246 to 6264 and 6737 to 6757 RPM. No cancelled speed |
| Minimum speed for 100 s | 1346 to 1355 RPM. No cancelled speed |
| Fan 0 at 3000, fan 1 on Automatic, 80 s | Fan 0 at 2993 to 3004 RPM, fan 1 stayed with macOS. No cancelled speed |
| Quit, three times | Automatic in the next reading |
| `kill -9` the app with a speed held | Automatic in the next reading. The helper exited 16 s later |
| `kill -9` the helper with a speed held (`sudo`) | macOS started the helper again, it wrote Automatic first, and the fans were on Automatic |
| `kill -9` the hardware test with both fans at 2500 (`sudo fanterm-probe proof`) | The guard process returned both fans to Automatic in the same second |
| Sleep for 68 s with 2500 held (`pmset sleepnow`, on the power adapter) | The helper wrote Automatic at the sleep. 2500 was back on both fans 6 s after the wake. A sleep of 3 s before it gave the same result |
| Overheat | Simulated fans only: `Automatic: heat, 106 C` |

**On the Mac16,5 (M4 Max), build 7, one tester:** a speed held for 5 minutes, a change of speed, the return to macOS, and quit with a speed held. All worked, with no cancelled speed.
The first speed took 8.2 s. The helper used 0.30% of one core there: that Mac has no `TVDM` sensor, so the helper reads all 146 core sensors each 2 s.

Not tested with build 8: a sleep of many minutes (build 6 did it two times on 2026-12-21, with the same result), the heat limit on real fans, and the M4. No more M4 tests are planned.

## Local build 9 on Mac17,10 — 2026-12-23

macOS 27.3, Developer ID signed, local installation. All 142 automated tests passed.
Build 8 returned both fans to Automatic before replacement. Build 9 restored both 3,000 RPM
requests. The helper sampled Automatic targets of zero on both fans at handoff.

| Boost | Targets in RPM | Measured RPM |
|---|---|---|
| 50% | 3125 and 3375 | 3132 and 3385 |
| 65% | 4063 and 4388 | 4052 and 4366 |

Both fans stayed in manual mode during these readings. The saved requests remained 3,000 RPM.
No deliberate thermal load was applied. Full blast during Moderate pressure, the emergency
cutoffs and the nonzero Automatic floor were exercised in simulation only for this build.

## Build 10 on Mac17,10 — 2026-12-29

Build 10 from `main` (29ecefa), Developer ID signed and notarized, installed in Applications. All 145 automated tests passed on GitHub.
Before it, FanTerm refused a speed with "Too hot (macOS heat warning)". The user reported build 8.

| Check | Result |
|---|---|
| Full blast while the Mac was hot | Stayed on, as the user reported |
| `notifyutil -g com.apple.system.thermalpressurelevel` | 2 (Heavy) |
| Full blast, a later look at the window | Requests and targets 6250 and 6750, speeds 6240 and 6750 RPM |

This is the first use of Full blast at Heavy pressure on real fans. Build 9 returned the fans to Automatic there.

Not recorded: the pressure level at the time of the speeds, the core temperature, the load and how long Heavy lasted. Not tested on real fans: the cutoff
above Heavy and the 105 °C limit during Full blast.

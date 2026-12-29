# FanTerm

Manual fan control for the Mac, with a toolbar menu and a window that looks like a green terminal.

On Mac17,10, FanTerm can raise the fan speed above your request for extra cooling. Other supported Macs use fixed speeds. When FanTerm quits, crashes or reaches a thermal cutoff, macOS controls the fans again.

![The FanTerm window with fan 0 at 2500 RPM and fan 1 at 1450 RPM](docs/images/window.png)

*The screenshots show simulated fans.*

## Status: beta

FanTerm is a beta. I use it each day on one Mac, a MacBook Pro with an M5 Max, and that is the only model that I test.

**The M4 is not tested by me.** One tester ran an earlier build on an M4 Max for some minutes, and it worked. I plan no more M4 tests. If you have an M4, you are the tester: watch your Mac, and see [Requirements](#requirements) for what FanTerm does to limit the risk and how to test your model.

**Found a problem?** Open a [GitHub issue](../../issues) for each problem, with:

- the Mac model and the macOS version
- the FanTerm build: the number in the name of the file that you downloaded, for example `FanTerm-1.0-build8.dmg`
- what you did, what you expected and what you saw
- the helper log (see [Problems](#problems))

**Found a security fault?** Do not open a public issue. See [SECURITY.md](SECURITY.md).

**Have a fix?** Open a pull request. Say on which Mac you tested it, and make sure that `swift test` passes. I merge it if it works.

Wrong fan control can make a Mac too hot. There is no warranty.

## Why I made it

**Why a terminal?** Because I love the terminal view. No other reason.

**Why another fan app?** Other fan control apps used too much CPU for such a small job. I wanted to vibe code one that does not, so I made my own with the help of Claude.

On my Mac, FanTerm uses about 0.1% of one core with its window open. The app that I used before took about 0.9%. With the windows closed there is no real difference: both use almost nothing. See [the measurements](docs/RESULTS.md).

## Features

- **Toolbar menu:** each fan, Automatic, Full blast, your saved presets, Start at Login.
- **Terminal window:** a slider and a number box for each fan. The fans can be linked.
- **Last speed:** it returns when you start the app again.
- **Keyboard and VoiceOver:** arrow keys move a slider by 50 RPM, Shift-arrow by 500 RPM.
- **Low CPU use:** about 0.1% of one core with the window open. No timer runs in the app when the window is hidden.
- **No third-party packages.** Swift and AppKit only. No network access.

## Adaptive cooling since build 9

On Mac17,10 without the `Ftst` switch, the slider and presets set your **request**. The helper chooses the highest of your request, that fan's last Automatic target immediately before taking control, and the temperature boost. The window shows your request, the applied target and measured RPM separately. **Automatic** releases control and clears the sample. Fans left on Automatic stay with macOS.

The Automatic target is a snapshot. In manual mode the target field shows FanTerm's command, so the helper cannot guarantee the current macOS minimum. Select Automatic to return to live macOS control. A saved request is sampled against a fresh Automatic target when control resumes.

The helper checks core sensors every two seconds. The boost is 50% of each fan's maximum at 80 °C, 65% at 85 °C, 80% at 90 °C and 100% at 95 °C. Below 80 °C there is no temperature boost. Moderate thermal pressure also requests 100% for each controlled fan. Increases apply on the next reading. Reductions require at least ten seconds of lower demand. These are FanTerm defaults. The curve and emergency transitions have been tested in simulation.

For example, with a 3,000 RPM request, a 3,700 RPM Automatic target and a 6,250 RPM maximum, the helper holds at least 3,700 RPM. At 90 °C it targets 5,000 RPM. **Full blast** requests each fan's own maximum in one command, even during Moderate pressure and, since build 10, Heavy pressure. Automatic could only make the fans slower then. A lower request still ends at Heavy. The 105 °C limit, higher pressure and the fault cutoffs still apply. Full blast stayed on at Heavy pressure on the Mac17,10. A later look showed both fans at their maximum. The time at Heavy was not recorded.

To roll back, select Automatic, quit FanTerm, restore the previous signed app in Applications, then reopen it and verify helper approval. The previous build treats saved requests as fixed speeds.

## Requirements

| Item | Value |
|---|---|
| Tested Mac | Mac17,10 (MacBook Pro, M5 Max) |
| Beta | Every other MacBook Pro with an M4 or M5 chip |
| macOS | 15 or later. Tested on 27.3 |

**Beta** means that nobody has tested FanTerm on that model. Wrong fan control can make a Mac too hot, and there is no warranty. On a beta model, FanTerm:

- asks you to accept the risk
- checks the fans at the first speed: it sets a middle speed, sees that the fans follow, and returns them to Automatic
- returns the fans to Automatic at 95 °C, not 105 °C
- sets all fans together on an M4, because macOS controls no fan there while one is manual

**A speed is slow on an M4.** macOS needs about 10 seconds to release the fans, and FanTerm waits up to 40 seconds. During a part of this time nobody controls the fans, so FanTerm looks at the temperature every 2 seconds. If you set a speed less than 10 seconds after Automatic, FanTerm waits for the rest of that time first.

Other Macs are not supported, and FanTerm changes nothing there. A MacBook Air has no fan.

**Does macOS make your fans faster when the Mac is hot?** This test can show it. It takes 5 minutes, makes a heavy load, holds the Mac below about 95 °C and changes no fan. NOT PASSED does not mean a fault: some Macs wait for a higher temperature, also the tested Mac17,10. Set the fans to Automatic first:

```
/Applications/FanTerm.app/Contents/MacOS/fanterm-probe load-test
```

**Test your model.** The test is in the app. It takes about 25 minutes, puts a heavy load on the Mac, asks you to let it sleep one time, and stops at 95 °C. Save your work and connect the power adapter. Then quit FanTerm and run this in Terminal:

```
sudo /Applications/FanTerm.app/Contents/MacOS/fanterm-probe proof | tee ~/Desktop/fanterm-test.log
```

Control-C stops the test and returns the fans to Automatic. Send the log in a GitHub issue. It contains the Mac model, the macOS version, speeds and temperatures, and no personal data.

## Install

1. Quit other fan programs.
2. Download `FanTerm-<version>.dmg` from [Releases](../../releases) and open it.
3. Drag FanTerm to Applications, then open it there.
4. FanTerm asks you to allow its helper. In **System Settings > General > Login Items & Extensions**, turn on FanTerm in the background list. macOS asks for an administrator.

Nothing is installed outside the app. The app and its helper are signed with a Developer ID and notarized by Apple.

**Update:** quit FanTerm, then drag the new version to Applications. macOS can ask you to allow the helper again.

**Remove:** choose **Remove FanTerm…** in the toolbar menu. It confirms that each fan is on Automatic before it removes the helper.

## How it works

```mermaid
flowchart LR
    U[You] --> A[FanTerm app<br/>your user]
    A -->|"set 0 2500 / auto"| S[(XPC service)]
    S --> H[Helper<br/>root]
    H -->|write, then read back| C[SMC<br/>fan controller]
    A -.->|read only| C
    H -.->|temperature| C
```

Only root can write fan speeds, so a small helper does that and nothing more. macOS starts it when the app connects, and it exits 15 seconds after the app disconnects. It accepts `auto`, `set` and, on adaptive models, `full`. It refuses speeds outside each fan's limits.

macOS checks the Apple signature of the sender of each message, and the helper gets only the messages of the FanTerm app from the same developer. macOS does not run the helper if its file was changed.

| Folder | Contents |
|---|---|
| `Sources/FanCore` | SMC access, fan limits, command parser |
| `Sources/HelperCore`, `Sources/fanterm-helper` | The root helper and its safety rules |
| `Sources/AppCore` | The connection to the helper, saved speeds |
| `Sources/FanTerm` | The menu and the window |
| `Sources/FanSim` | Simulated fans for the tests |
| `Sources/fanterm-probe` | Hardware tests and CPU measurement |

## Safety

The rules are in the helper, so they also work when the app hangs.

| Event | Result |
|---|---|
| The app quits, crashes or disconnects | Automatic |
| The Mac goes to sleep | Automatic, so that the fans can stop. Your speed returns about 5 seconds after you wake the Mac |
| A core reaches 105 °C (95 °C on a beta model), or pressure reaches Heavy (above Heavy during Full blast, Moderate on fixed-speed models) | Automatic. The app forgets the speed |
| Adaptive cooling loses pressure data, cannot read core temperatures after retries, loses a target, or sees less than 70% of target for 10 seconds | Automatic. The app keeps the request for the next start |
| Fixed-speed mode cannot read the temperature for about 6 seconds | Automatic. The app keeps the speed for the next start |
| A write is not confirmed | Automatic |
| A fixed-speed fan loses its speed for 60 seconds: it is not manual, has another target, or turns at less than 70% of its target | Automatic. The app keeps the speed for the next start |
| The helper crashes | macOS starts it again in about 10 seconds, and it writes Automatic first |

![The FanTerm window with the message: Too hot (106 C). The fans returned to Automatic](docs/images/overheat.png)

Why 105 °C: on Automatic, macOS itself let this Mac reach 101 °C at full load. See [the measurements](docs/RESULTS.md).

## Development

| Command | Result |
|---|---|
| `swift test` | Runs all tests with simulated fans. GitHub runs them for each push to `main` and each pull request |
| `swift build && .build/debug/FanTerm --simulate --show` | Starts the app with simulated fans. It writes nothing to the Mac |
| `kill -USR1 <pid>` | Starts or stops a simulated overheat in that app |
| `.build/release/fanterm-probe read` | Shows the real fan state. No administrator rights |
| `scripts/measure-cpu.sh fanterm 60` | Measures the CPU use |
| `scripts/step1.sh` | Runs the hardware test. About 25 minutes, with a heavy load |
| `scripts/release.sh` | Builds the signed and notarized disk image. It needs your own Developer ID certificate |

These commands need the Apple command line tools with Swift 6 (`xcode-select --install`).

`step1.sh` checks if another Mac model behaves like the tested one. It writes fan speeds with administrator rights, and stops at 95 °C. If it passes, send the log, so that the model can go into `Sources/FanCore/SupportedMac.swift`.

## Problems

| Message | Action |
|---|---|
| The helper does not run | Quit FanTerm and open it again. If the toolbar menu shows **Allow the helper…**, choose it, then turn on FanTerm in System Settings |
| Another program controls the fans through the helper | Quit the other copy of FanTerm |
| Macs Fan Control is also running | Quit it. Two fan programs cancel each other |
| macOS did not release the fans | Only on an M4. The fans are on Automatic. Wait a minute, then set the speed again |
| macOS did not take the fans again | Only on an M4. A test switch stays on, so nobody controls the fans. Restart the Mac |
| Fan control not available | A macOS update changed the fan keys. FanTerm writes nothing |

Helper log:

```
/usr/bin/log show --last 1h --predicate 'subsystem == "io.github.kalwaleed.fanterm.helper"'
```

## Known limits

- Only one Mac model is tested. The M4 code follows public research ([macos-smc-fan](https://github.com/agoodkind/macos-smc-fan)) and tests on one M4 Max. There, speeds and the return to macOS worked. Not tested there: a speed held for a long time, sleep, the heat limit, and if macOS makes the fans faster than their minimum when the Mac is hot.
- If the helper crashes on an M4, macOS controls no fan until the helper starts again, in about 10 seconds.
- If you put the app in the Trash yourself, its entry can stay in Login Items & Extensions for some time. Use **Remove FanTerm…** instead.

## Documents

- [Results](docs/RESULTS.md): hardware measurements.
- [Terms](CONTEXT.md): the words that this project uses.
- [Security](SECURITY.md): how to report a security fault.
- [License](LICENSE): MIT, no warranty.

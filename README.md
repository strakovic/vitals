<p align="center">
  <img src="docs/art/hero.png" alt="Your Mac's vital signs. The Vitals panel hangs from the menu bar and shows CPU, GPU, memory, a live chart, and every app and AI chat.">
</p>

<p align="center">
  <a href="https://github.com/strakovic/vitals/releases/latest/download/Vitals.dmg"><b>Download for Mac</b></a> ·
  <a href="https://strakovic.github.io/vitals/">Try the live demo</a> ·
  <a href="#install">Install</a> ·
  <a href="#how-it-works">How it works</a>
</p>

<p align="center">
  Free and open source (MIT) · 1.9 MB · Signed by diferent LLC, notarized by Apple · No accounts, no tracking, no admin password
</p>

## Install

Download [Vitals.dmg](https://github.com/strakovic/vitals/releases/latest/download/Vitals.dmg), open it and drag Vitals into Applications.

Or paste this into Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/strakovic/vitals/main/install.sh | bash
```

You need a Mac with Apple silicon (M1 or newer) and macOS 14 Sonoma or later. Vitals opens at login. You can turn that off in its Settings.

**To update,** click Vitals in the menu bar and press Quit (from 1.3 on, it is in Settings). Then drag the new one in. Or run the line above, it does that for you. Your history and settings stay.

## What it does

**CPU, GPU and memory share one live chart.** Move over it, and the big numbers go back to that moment. Below are your apps, the hardest working first. When memory is full, the biggest first. Point at an app and press Quit. If it hangs, Force comes after 10 seconds.

**Every AI chat by its name.** Claude Code, Codex, Gemini CLI, Aider, OpenCode, Amp, Goose, Cursor Agent, Copilot CLI, Qwen Code and Crush are in the list with your apps. Under each one you see its chats, and how much their work uses. Claude Code chats have their own name, the others the name of the folder they work in. Pause a chat for up to five minutes, or end it.

<img src="docs/art/slow.png" alt="When your Mac gets slow, a small window says why: about 30% slower from heat, and which chat is using 72% of the CPU.">

**When your Mac gets slow, it says why.** A small window names the cause: the chat, the app, full memory or heat. One button helps: it pauses the work, stops it, quits the app or shows you where to look. It does nothing before you press, and it comes at most every ten minutes, never over a full screen app.

<img src="docs/art/tour.png" alt="Three pages of Vitals: Boost with the apps you don't use, Temperature with the speed lost to heat, and Battery with the charge limit.">

**Boost** knows when you last used each app. The ones you don't need are ticked already. Press Free, and see how much memory came back. It is a normal Quit, so every app can save first. If you turn it on, Vitals also closes apps by itself, after an hour or more of work without them: apps without a window, and ones you ticked. It lists the last ones it closed, so you can open them again.

**Heat costs speed, and Vitals tells you about how much.** You see the temperature of the Mac and of the chip, and the speed that is gone right now. This is an estimate, and not every chip lets apps read it.

**Battery care.** If your macOS has a charge limit, choose it here (80 to 95%, or off), and charge to 100% once before a trip. Vitals also tells you when the battery gets hot. On a Mac without a battery, disk activity takes its place.

**Keep awake.** Your Mac stays on while a chat is working, always, or while an app you choose is open. If you want, also with the lid closed. A closed Mac still goes to sleep when it gets too hot, and on battery at 20% or after 5 minutes without internet. When no AI is working, it needs the charger. Don't put it in a bag while it works.

**A month of history.** Click any number to see its last 15 minutes, its last month and everything between. For CPU, GPU, memory and power you also see the apps that used the most. Export it all as a table in Settings, or with:

```bash
/Applications/Vitals.app/Contents/MacOS/Vitals --export history.csv
```

**Your menu bar, your way.** Choose which numbers you see and in what order. ⌃⌥⌘V opens Vitals from any app, and a right click on it opens a short menu.

## What it does by itself

- It opens at login.
- It shuts down the iOS Simulators ten minutes after your AI chats have finished, but never while you use them yourself.
- It shows the small window when the Mac is slow, and a notification when the battery is hot.

You can turn each of these off. Everything else happens only when you ask: pausing a chat, quitting an app, the charge limit, keeping the Mac awake, and closing apps you don't use.

## So light, you can leave it on

| | |
|---|---|
| CPU, with the panel closed | 0.1% of the whole chip (about 1% of one core) |
| Memory | about 40 MB |
| One look at every process | about 3 ms |
| Download | 1.9 MB, 4.5 MB on your disk |

Measured on a MacBook with M3, 8 cores and 16 GB of memory.

While the panel is closed, Vitals only draws its numbers in the menu bar, and looks at your apps once a minute. It looks more often only while the panel is open, while the Mac is slow, or when the menu bar shows your working chats.

## Privacy

Vitals sends nothing and loads nothing. There are no accounts, no tracking and no check for updates. Only when your Mac works on battery with the lid closed, it asks macOS if there is still an internet connection.

What it measures stays on your Mac, in `~/Library/Application Support/Vitals`. It takes about 5 MB a year. The settings are in `~/Library/Preferences/app.diferent.Vitals.plist`.

## How it works

Everything is read from macOS itself, without an admin password. Some of these interfaces are not documented by Apple.

| What | From |
|---|---|
| CPU | `host_processor_info` |
| Memory | `host_statistics64`, `vm.swapusage` |
| GPU, and GPU for each app | IOAccelerator performance statistics |
| Temperature | the sensor in the battery, and the sensors in the chip (IOHIDEventSystem) |
| Speed lost to heat | the heat level of macOS, the cores it still allows, and the speed of the chip (IOReport) |
| Power and battery | `AppleSmartBattery` |
| CPU, memory and energy for each app | `proc_pid_rusage`, added up by the app that started each process |
| Claude Code chats | the session files that Claude Code writes in `~/.claude/sessions` |
| Other agents | their processes, found by name |
| Charge limit | the service behind the charge limit in System Settings |

macOS keeps the charge limit itself. Vitals only sets the number, as System Settings does, and never writes to the hardware. Sleep with the lid closed is switched off only if you choose "Also with the lid closed", and Vitals switches it on again when the work is done.

Vitals starts other programs only when it has something to do: Apple's own `simctl`, `launchctl` and `pmset`, and a small copy of itself. If Vitals ever stops, that copy lets a paused chat go on, and switches sleep with the lid closed on again.

## Build from source

```bash
git clone https://github.com/strakovic/vitals.git
cd vitals
./build.sh install     # build, copy to /Applications, open at login
```

To update, run `git pull` and `./build.sh install` again. `./build.sh` alone only makes `build/Vitals.app`, and `./build.sh release` makes the zip and the disk image for GitHub. Vitals is a Swift package without dependencies. The Xcode command line tools are enough.

Helpful while you work on it:

```bash
.build/release/Vitals --snapshot build/shots --demo   # pictures of the main pages with sample data
.build/release/Vitals --dump                          # print every reading once
.build/release/Vitals --timing                        # how long each reading takes
```

The icon and the pictures on this page are drawn in code: `tools/make-icon.swift` and `tools/make-art.swift`.

## Uninstall

In Vitals, open Settings, turn off "Open at login" and press Quit. Then delete:

- `/Applications/Vitals.app` (or `~/Applications/Vitals.app`, if you may not write to Applications)
- `~/Library/Application Support/Vitals`
- `~/Library/Preferences/app.diferent.Vitals.plist`
- `~/Library/LaunchAgents/app.diferent.Vitals.plist`, if you built it from source

A charge limit that you set stays in macOS. You can change it in System Settings, Battery.

## License

MIT. Made by [diferent](https://diferentlabs.com). The headline font on the website is Source Serif 4, under the [SIL Open Font License](docs/fonts/OFL.txt).

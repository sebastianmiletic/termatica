<p align="center">
  <img src="Resources/AppIcon.png" width="104" alt="Termatica">
</p>

<h1 align="center">Termatica</h1>

<p align="center"><strong>Native macOS terminal under 2 MB</strong><br>
No. 1 in aggregate throughput in our six-terminal Apple M4 comparison</p>

<p align="center">
  <a href="https://github.com/sebastianmiletic/termatica/releases/latest/download/Termatica-macOS-universal.dmg"><strong>Download DMG</strong></a> ·
  <a href="https://github.com/sebastianmiletic/termatica/releases/latest/download/Termatica-macOS-universal.zip">ZIP</a> ·
  <a href="https://github.com/sebastianmiletic/termatica/releases/latest">Release notes</a> ·
  <a href="docs/INSTALL.md">Install &amp; verify</a>
</p>

Run shells, coding agents and SSH sessions side by side in native tabs and
split panes. Termatica runs on Apple Silicon and Intel Macs with macOS 13 or
later. It uses AppKit by default and offers an optional Metal renderer.

## Get started

Drag **Termatica.app** into Applications and open it. Builds are signed and
are not Apple-notarized. See [first launch and checksums](docs/INSTALL.md).

A fresh install opens with Ghost Glass, SF Mono 11, AppKit, a borderless
tiled layout and a compact prompt. Existing profiles keep their settings.
See [configuration](docs/CONFIGURATION.md) for the defaults.

| Command | Action |
|---|---|
| `t` | Show commands |
| `t c` | Change settings, themes and keybindings |
| `t ssh` | Manage SSH hosts and open remote panes |
| `t sm` | Monitor system resources |
| `termatica bench` or `t b` | Run a local benchmark in this terminal |
| `t u check` | Check for an update |
| `t u` | Download, verify and install the latest release |

Restart Termatica after updating. The optional launch check tells you when a new version is available.

## Which renderer should I use?

AppKit is the default. For sustained scrolling on Apple Silicon, try
Metal with `t c set appearance.renderer metal`. Switch back with
`t c set appearance.renderer appkit`.

[1.19 measurements](benchmarks/2026-12-29-v1.19.0) cover power,
memory and key echoes on an M4 Mac. Metal can present small keyboard
updates without vertical sync. Choose a mode with
`t c set appearance.metalPresentation adaptive`.

| Metal mode | Behavior |
|---|---|
| `adaptive` | Default. Skip sync for small keyboard echoes. |
| `synchronized` | Keep vertical sync on to avoid tearing. |
| `immediate` | Disable vertical sync for every frame. Scrolling may tear. |

Both renderers reduce redraws during sustained log floods. To keep
the regular frame rate, run `t c set appearance.adaptiveOutput off`.

## Performance

**Termatica 1.17.0 won 58/60 throughput measurements** in five rounds
on one Apple M4 Mac with 16 GB of memory. Overall throughput was 150.3 MB/s,
compared with [296.2 MB/s in the previous series](benchmarks/2026-12-27-v1.16.0).
System load and power conditions varied.

| Terminal | Parser | Render enabled | Overall | Wins |
|---|---:|---:|---:|---:|
| Termatica | 147.1 | 153.5 | **150.3** | 58/60 |
| Kitty | 75.8 | 60.3 | **67.6** | 2/60 |
| Alacritty | 58.3 | 73.1 | **65.3** | 0/60 |
| Ghostty | 36.4 | 38.6 | **37.5** | 0/60 |
| Rio | 32.5 | 34.2 | **33.3** | 0/60 |
| WezTerm | 30.3 | 24.5 | **27.3** | 0/60 |

Rates are geometric means in MB/s. Each round ran six workloads in two
modes with three repetitions each. Render-enabled throughput measures
accepted output while drawing can continue asynchronously. Startup,
memory use and input latency are separate measures.

In three fresh 1.17.0 sessions, median child startup fell from 98.9 to 22.8 ms
and idle memory fell from 52.4 to 43.9 MiB. Under scrolling load,
Termatica used 177.9 MiB, the largest footprint among the six apps.

[Every result and driver log](benchmarks/2026-12-28-v1.17.0) · [Startup, memory and latency](benchmarks/2026-12-28-v1.17.0/SESSION.md) · [Method](docs/BENCHMARKS.md)

## Run it yourself

```sh
termatica bench          # Local throughput and offscreen paint timings
termatica bench ai       # Synthetic coding assistant output
termatica bench all      # Compare installed terminals
termatica bench full     # Five rounds with rotated launch order
termatica bench history  # Review complete comparisons
```

The local test needs no other app. Comparisons use Kitty's benchmark driver
and open temporary terminals. Results stay in your shell.

## Documentation

[Commands](docs/CLI.md) · [Shortcuts](docs/KEYBOARD.md) · [Configuration](docs/CONFIGURATION.md) · [SSH](docs/SSH.md) · [Automation](docs/AUTOMATION.md) · [Features](docs/FEATURES.md)

## Build

With Apple Command Line Tools installed, run `make check` to build and test
the universal app, then `make run` to launch it. Run `make benchmark-stream`
for the four-pane streaming regression test.

[Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [MIT license](LICENSE)

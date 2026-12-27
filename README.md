<p align="center">
  <img src="Resources/AppIcon.png" width="104" alt="Termatica">
</p>

<h1 align="center">Termatica</h1>

<p align="center"><strong>Native macOS terminal under 2 MB</strong><br>
No. 1 in all 60 throughput measurements across five Apple M4 runs</p>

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

## Performance

**Termatica 1.16.0 won 24/24** in the first two rounds, averaging
294.0 MB/s. It kept the lead in three more rounds. Here are the results
across all five rounds on one Apple M4 Mac with 16 GB of memory.

| Terminal | Parser | Render enabled | Overall | Wins |
|---|---:|---:|---:|---:|
| Termatica | 295.5 | 296.8 | **296.2** | 60/60 |
| Alacritty | 150.9 | 180.3 | **165.0** | 0/60 |
| Kitty | 125.3 | 118.0 | **121.6** | 0/60 |
| Ghostty | 80.5 | 87.6 | **84.0** | 0/60 |
| Rio | 85.2 | 78.7 | **81.9** | 0/60 |
| WezTerm | 78.0 | 67.2 | **72.4** | 0/60 |

Rates are geometric means in MB/s. Each round ran six workloads in two
modes with three repetitions each. Render-enabled throughput measures
accepted output while drawing can continue asynchronously. Startup,
memory use and input latency are separate measures.

[Every result and driver log](benchmarks/2026-12-27-v1.16.0) · [Method](docs/BENCHMARKS.md) · [Startup and memory](docs/BENCHMARKS.md#115-development-comparison)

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

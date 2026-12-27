<p align="center">
  <img src="Resources/AppIcon.png" width="104" alt="Termatica">
</p>

<h1 align="center">Termatica</h1>

<p align="center"><strong>Native macOS terminal under 2 MB</strong><br>
No. 1 for aggregate throughput in our six-terminal Apple M4 benchmark</p>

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

**196.2 MB/s overall** across two runs on Apple M4. Termatica led both
runs and won 14 of 24 individual tests. Alacritty led image streams and
render-enabled Unicode. Kitty led long escape sequences.

| Terminal | Parser | Render enabled | Overall | Wins |
|---|---:|---:|---:|---:|
| Termatica | 201.3 | 191.2 | **196.2** | 14/24 |
| Alacritty | 154.5 | 180.6 | **167.1** | 6/24 |
| Kitty | 129.1 | 102.8 | **115.2** | 4/24 |
| Rio | 84.3 | 84.6 | **84.4** | 0/24 |
| Ghostty | 79.0 | 85.1 | **82.0** | 0/24 |
| WezTerm | 80.2 | 70.3 | **75.1** | 0/24 |

Rates are in MB/s. Overall is the geometric mean of six workloads in two
modes across two runs. Each workload used three repetitions. Render-enabled
throughput measures accepted data while drawing can happen asynchronously.
Startup, memory and input latency are separate measures.

[All results and raw logs](benchmarks/2026-12-27-v1.15.1) · [Method and limitations](docs/BENCHMARKS.md) · [Startup and memory](docs/BENCHMARKS.md#115-development-comparison)

## Run it yourself

```sh
termatica bench          # Local throughput and offscreen paint timings
termatica bench all      # Compare installed terminals
termatica bench saved    # Rerun Termatica against saved results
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

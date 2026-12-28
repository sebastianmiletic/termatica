# Session performance on Apple M4

Termatica 1.17.0, macOS 27.0 (26A428), 16 GB. The power source was not controlled across all runs. These tests measure different stages of use. The [throughput matrix](README.md)
is scored separately.

## Launch and memory

| Terminal | Probe ms | First frame ms | Idle MiB | Loaded MiB |
|---|---:|---:|---:|---:|
| Termatica 1.17.0 | 22.8 | 97.6 | 43.9 | 177.9 |
| Termatica 1.16.0 | 98.9 | 140.7 | 52.4 | 201.1 |
| Alacritty | 224.9 | — | 67.4 | 94.9 |
| Ghostty | 289.0 | — | 69.1 | 66.8 |
| Kitty | 527.6 | — | 71.6 | 74.5 |
| Rio | 386.7 | — | 46.0 | 53.6 |
| WezTerm | 185.6 | — | 57.2 | 112.5 |

The probe clock starts just before the launcher is invoked and stops at
entry into the native child after /bin/zsh -f. Ghostty uses macOS open
with a new instance. Other apps launch directly. Termatica’s separate
frame timer starts inside main and ends at first frame submission.
Neither metric measures a fully painted interactive login prompt.

Each value is a median of three fresh launches per app, rotating order
each round. This series follows a window timing experiment and a partial run that stopped after
a Ghostty cursor reply timed out. The final probe tolerates unrelated
replies and allows two seconds for each response. No earlier measurements are included in the tables.

### Window timing

An [early show experiment](measurements/window-trial.json) increased
initial idle CPU to 0.660%. [Deferring the entire window](measurements/later-window.json)
reduced this cost but slowed [warm first-frame submission](measurements/later-warm.json)
from 159.6 to 180.3 ms. The release prepares the window in the earlier
AppKit callback and shows it in the normal completion callback. These
callbacks are separate from the renderer, key and soak harnesses, which
create their own views directly.

The dedicated warm test alternates builds with a persistent tiled
profile, a /bin/echo child and one discarded warmup per version. Each
median covers 20 launches. First submission may precede window visibility.

| Median frame submission | 1.16.0 | 1.17.0 |
|---|---:|---:|
| [Window experiment](measurements/early-warm.json) | 81.87 ms | 64.67 ms |
| [Release verification](measurements/warm.json) | 75.55 ms | 57.41 ms |

Repeated launches varied with machine conditions. The session comparison
uses new profiles for each launch and a different child process, so its
frame times are reported separately.

macOS physical footprint covers the terminal process only. Idle values
were sampled after 1.2 seconds of settling and five seconds of idle time.
Loaded values follow 100 status requests and 600 bursts of 16 styled lines
each. Monaco 11 was requested. Layout, window dimensions, startup flags,
scrollback settings, OS caches and helper processes may differ. A small
difference in a single series is insufficient evidence for a general ranking.

## CPU and energy

| Terminal | Idle CPU % | Active CPU % | Idle mW | Active mW |
|---|---:|---:|---:|---:|
| Termatica 1.17.0 | 0.016 | 10.275 | 0.089 | 210.972 |
| Termatica 1.16.0 | 0.019 | 16.955 | 0.102 | 496.854 |
| Alacritty | 0.029 | 1.023 | 0.238 | 13.124 |
| Ghostty | 0.495 | 7.730 | 1.878 | 17.669 |
| Kitty | 0.223 | 2.998 | 3.399 | 47.334 |
| Rio | 0.022 | 1.285 | 0.207 | 11.563 |
| WezTerm | 0.023 | 5.768 | 0.112 | 68.625 |

CPU is a percentage of one core. Active intervals include status requests,
the paced scroll workload and waits for replies. The probe calculates
average process power from the macOS ri_energy_nj counter. A missing or
unchanged energy reading is unavailable. This excludes display power,
external processes and battery discharge. Compare like workloads with
care because slower replies can lower the average rate of work.

### Unplugged check

Three additional rounds per build sampled whole-Mac discharge roughly
once per second and the app's process energy counter at each interval
boundary. The system sensor repeated readings across workload changes.
The [raw samples](measurements/battery.json) cannot isolate the terminal's
contribution to system discharge or predict hours of battery life.

| Median active process power | mW |
|---|---:|
| Termatica 1.16.0 | 461.5 |
| Termatica 1.17.0 | 116.6 |

## Terminal replies

| Terminal | Reply p95 ms | With scrolling p95 ms |
|---|---:|---:|
| Termatica 1.17.0 | 0.133 | 0.206 |
| Termatica 1.16.0 | 0.147 | 0.240 |
| Alacritty | 0.126 | 0.208 |
| Ghostty | 0.205 | 0.306 |
| Kitty | 3.564 | 3.463 |
| Rio | 0.360 | 0.344 |
| WezTerm | 3.937 | 4.129 |

These are medians of the within-run 95th percentiles for an ANSI cursor
position request, with and without preceding scroll traffic. They include
PTY traffic, parsing and the reply. Each burst is paced to a minimum
interval of about 8.3 ms. These results exclude keyboard and display time.

[Raw round data](measurements/final.json) · [App versions](run-1/manifest.tsv)

## Drawing and input

| Task, 95th percentile | 1.16.0 | 1.17.0 |
|---|---:|---:|
| ASCII scroll paint | 0.796 ms | 0.479 ms |
| Parse to offscreen paint | 0.781 ms | 0.471 ms |
| Mixed Unicode and ANSI, AppKit work | 7.296 ms | 5.903 ms |
| Mixed Unicode and ANSI, Metal work | 2.351 ms | 1.030 ms |

One 240-frame harness run per build. AppKit uses an offscreen surface.
Metal work combines snapshot building, encoding and GPU execution. In
the mixed test the median Metal completion interval was 16.66 ms
(about 60 completions per second). The separate 360-frame Metal test
recorded 8.42 ms median and 9.36 ms p95 between completions. This does
not establish sustained 120 FPS on screen.

[1.16.0 timing data](measurements/previous.json) · [1.17.0 timing data](measurements/current.json) · [Metal stages](measurements/metal.json)

The input test sends 60 synthetic key events through normal key handling
to a raw PTY running cat. The endpoints differ. AppKit stops at the end
of drawing. Metal waits for a drawable presentation timestamp from the OS.
Neither includes the physical keyboard switch or pixel response.

| Endpoint | Median | P95 | P99 |
|---|---:|---:|---:|
| [AppKit drawing](measurements/key-appkit.json) | 0.42 ms | 0.67 ms | 37.21 ms |
| [Metal presentation](measurements/key-metal.json) | 37.93 ms | 38.94 ms | 71.82 ms |

The p99 values are the slowest observations in these small samples.
One earlier development run timed out while waiting for a Metal frame.
The final test tracks the first generation containing the echo so that
newer submissions cannot move the target while it waits.

## Pane scaling

| Models | Process MiB | Stream p95 µs | Synthetic echo p95 µs |
|---:|---:|---:|---:|
| 1 | 12.6 | 6.3 | 22.8 |
| 2 | 15.7 | 5.8 | 20.1 |
| 4 | 21.4 | 6.6 | 21.4 |
| 8 | 33.5 | 6.3 | 21.7 |
| 16 | 57.4 | 6.8 | 25.3 |

Each model holds 6,000 seeded rows. The harness rotates 256 updates
between views, exercises resize and scrolling, and checks incremental
output against a full reconstruction. These measurements exclude live
shells, native window backing stores and display refresh.

## Stability

The four-pane model ran for 30.0 minutes and checked
150,239 snapshots. It fed 320.9 MiB
of mixed text, switched alternate screens, resized panes, scrolled and
cleared history 144 times. The sampled footprint peaked at
20.8 MiB and ended at 20.4 MiB.
This is a bounded synthetic test. It cannot rule out leaks in longer
sessions or other workflows.

[Session data](measurements/soak.json) · [Metal stress test](measurements/graphics.txt)

~~~text
phase5-soak ok seconds=120.0 frames=7293 mib=113.9 memory-start-mib=70.0 memory-max-mib=131.8 memory-end-mib=120.8 memory-limit-mib=256 cache-bytes=5242884 max-in-flight=1 reversals=0
~~~

## Throughput across versions

We ran each version three times on battery using `t b saved`, Monaco 11,
and three repetitions per workload. The launch order was 1.16, 1.17,
1.17, 1.16, 1.16, 1.17. The median of the 12-workload geometric means
was 299.9 MB/s for 1.16 and 300.2 MB/s for 1.17. The difference falls
within run-to-run variation. [All six runs](measurements/paired.json)

These short Termatica-only runs were much faster than the separate
six-terminal comparison (150.3 MB/s). System load varied during testing.
We use only the six-terminal runs for rankings.

## Reproduce

Use the same versions, machine, font and power source. Run each
measurement separately. To include a previous version pass its bundle
path with --baseline to scripts/benchmark-session.py.

~~~sh
make release benchmark-harness
make benchmark-session
python3 scripts/benchmark-launch.py /path/to/previous.app build/Termatica.app build/warm.json
python3 scripts/benchmark-session.py build/battery.json --battery --baseline /path/to/previous.app --only baseline termatica
python3 scripts/check-session.py build/session.json
make benchmark-panes
make benchmark-key
make benchmark-soak
TERMATICA_CONFIG_DIR="$PWD/build/experience" build/TermaticaBenchmark --benchmark-experience 240 3
TERMATICA_CONFIG_DIR="$PWD/build/experience" build/TermaticaBenchmark --benchmark-metal 360
TERMATICA_CONFIG_DIR="$PWD/build/experience" build/TermaticaBenchmark --phase5-soak 120
~~~

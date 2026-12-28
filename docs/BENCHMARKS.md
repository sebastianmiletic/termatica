# Terminal benchmarks

This document reports measured results, the commands that produced them, and
the limits of those measurements. It does not infer terminal compatibility or
visual quality from throughput alone.

## 1.19.0 measurements

[Adaptive rendering and input](../benchmarks/2026-12-29-v1.19.0) compares 1.18 and 1.19.
Pass `--changing --full-history` to the session probe for 60,600 numbered lines.
The immediate and one-second memory samples are reported separately.
The Metal key test also records GPU completion relative to the key and presentation.

## 1.18.0 measurements

[AppKit and Metal](../benchmarks/2026-12-28-v1.18.0) covers repeated and changing output, process energy, memory and PTY echo timing.
Use the session probe's `--renderer appkit` or `--renderer metal` option and add `--changing` to number the lines.

## 1.17.0 measurements

[Throughput by workload](../benchmarks/2026-12-28-v1.17.0) · [Session performance and raw data](../benchmarks/2026-12-28-v1.17.0/SESSION.md)

These developer commands run from the repository root on macOS.

| Command | What it checks |
|---|---|
| `make benchmark-session` | Fresh isolated launches, physical footprint, CPU, process energy and cursor query replies for six apps. Writes `build/session.json`. |
| `make benchmark-panes` | One to sixteen terminal models with 6,000 history lines each. Compares incremental and full frames. |
| `make benchmark-key` | A synthetic key event, a real PTY running cat and either AppKit drawing or a Metal presentation timestamp. |
| `make benchmark-soak` | Thirty minutes of four-pane model checks. Override duration with `SOAK_SECONDS=60` for a smoke test. |

The session runner expects all six apps. Use `python3 scripts/benchmark-session.py build/session.json --only termatica`
for a local check after `make release`. To measure a previous signed bundle too,
pass `--baseline /path/to/Termatica.app` without `--only`. A failed sample
is recorded as an error and makes the command exit unsuccessfully.
The installer, regular startup and `termatica bench` never start these
developer tests.

## Terminal benchmark

`termatica bench`, `termatica benchmark` and `t b` run in the CLI process,
with no app connection or external benchmark driver required. Interactive
output shows progress and a table. Narrow terminals drop the FPS column.
Set `NO_COLOR=1` to disable colors. Redirecting output removes progress and
terminal controls.

The throughput table reports median parser and screen-model rates over three
1 MiB inputs per workload. The AppKit test warms a 720 × 440 offscreen surface
and times 20 paints each for text and text with an image. FPS is derived from
median paint time. It excludes Metal, the window server and display latency.
The footprint is that of the temporary benchmark process.

`termatica bench all` or `t b a` runs Kitty's kitten driver in isolated
processes for Termatica, Kitty, Ghostty, Alacritty, WezTerm and Rio when
installed. It requires Kitty. The runner requests the selected font and size,
uses a private working directory and copies the active Termatica configuration.
Missing apps are labeled. A failed or incomplete workload returns a nonzero
status and preserves its previous successful result.

`termatica bench saved` measures Termatica again and marks cached peers with
an asterisk. The run directory contains an exact matrix, version manifest,
timestamps and logs. Use `TERMATICA_BENCHMARK_REPETITIONS=3 termatica bench all`
to repeat each workload three times. Comparison rates use the driver's MB/s
units. These differ from the local test's MiB/s and workloads.

### More benchmark modes

| Command | Measurement |
|---|---|
| `t b ai` | Synthetic Markdown, code review, diffs, tool logs and progress output |
| `t b streaming` | The same workloads in 32-byte chunks |
| `t b multitasking` | Four terminal models fed in turn with 4 KiB chunks |
| `t b stress` | Four models with 4 MiB per model per sample |
| `t b full` | Five fresh comparisons, rotating the launch order each round |
| `t b history` | Up to 20 recent complete six-terminal comparisons |
| `t b compare` | Termatica’s per-workload changes between the latest two complete comparisons |
| `t b export json` | Latest complete matrix in MB/s, also available as `csv` or `md` |

Local throughput counts all bytes across the models. The models run in one
process and use synthetic fixtures. The paint test still uses one view.
Streaming feeds the parser continuously without network delays. Use the
results to compare configurations with the same mode and machine.

`full` defaults to three repetitions. Each round starts the next terminal
in the list first. The report commands skip partial and saved comparisons.
Check font and app versions in each manifest before drawing conclusions.
The default result directory is `$HOME/Library/Caches/Termatica/Benchmarks`.
Set `TERMATICA_BENCHMARK_OUTPUT_ROOT` to keep a separate series.

Set `TERMATICA_PROFILE=1` when launching the app executable to log
cumulative PTY bytes, read attempts in delivered batches, batch count,
peak queued bytes, parser lock wait and decode time to stderr at queue
drain. Profiling adds overhead. Leave it unset for comparisons.

[1.16.0 results and reproducibility checks](../benchmarks/2026-12-27-v1.16.0) · [1.15.1 comparison, individual results and logs](../benchmarks/2026-12-27-v1.15.1)

## Termatica 1.12.0 fresh six-terminal result

On 2026-08-13, the Phase 10 release candidate and all five installed comparison
terminals were freshly measured on the same Apple M4 Mac with 16 GB memory,
Monaco 11 where configurable, three throughput repetitions, and five
shell-ready launches. The Mac was on AC power and the one-minute load
average was 1.75 when the run was inspected, so these absolute values are not
comparable to runs captured under different power or load conditions.

| Terminal | 15-workload geo mean | Shell-ready median | Physical footprint | App allocation |
|---|---:|---:|---:|---:|
| Termatica 1.12.0 | **237.5 MB/s** | 5.170 ms | **26.0 MiB** | **1,408 KiB** |
| Kitty 0.48.1 | 108.1 MB/s | 7.473 ms | 118.2 MiB | 160,080 KiB |
| Ghostty 1.3.1 | 87.1 MB/s | 5.029 ms | 135.7 MiB | 63,484 KiB |
| Alacritty 0.17.0 | 154.6 MB/s | 6.972 ms | 142.6 MiB | 14,328 KiB |
| WezTerm 20240203 | 63.8 MB/s | 5.425 ms | 48.9 MiB | 259,840 KiB |
| Rio 0.5.2 | 95.8 MB/s | **4.687 ms** | 88.4 MiB | 41,992 KiB |

The geometric mean covers six parser, six render-enabled, and three scrollback
workloads. Render-enabled throughput measures accepted input, not confirmed
display completion. Startup ends when the child writes and syncs a marker, not
when a frame becomes visible. Physical footprint is one post-settle sample.
Every raw result is committed under
`benchmarks/2026-08-13-v1.12.0-matrix`.

## Termatica 1.9.0 fresh six-terminal result

On 2026-08-11, the Phase 7 release candidate and all five installed comparison
terminals were measured in fresh isolated processes on an Apple M4 Mac with
16 GB memory. The run used Monaco 11 where a terminal exposed an isolated font
setting, three throughput repetitions, and five shell-ready launches. Higher
throughput is better; lower startup, memory, and allocation are better.

| Terminal | 15-workload geo mean | Shell-ready median | Physical footprint | App allocation |
|---|---:|---:|---:|---:|
| Termatica 1.9.0 | **232.2 MB/s** | 5.696 ms | **26.0 MiB** | **1,360 KiB** |
| Kitty 0.48.1 | 108.7 MB/s | 6.225 ms | 118.1 MiB | 160,080 KiB |
| Ghostty 1.3.1 | 87.3 MB/s | 6.536 ms | 79.4 MiB | 63,484 KiB |
| Alacritty 0.17.0 | 161.7 MB/s | 5.800 ms | 66.5 MiB | 14,328 KiB |
| WezTerm 20240203 | 63.3 MB/s | 5.910 ms | 42.4 MiB | 259,840 KiB |
| Rio 0.5.2 | 93.9 MB/s | **4.874 ms** | 38.0 MiB | 41,992 KiB |

The geometric mean covers the six parser, six render-enabled, and three
scrollback workloads emitted by the common harness. The complete raw terminal
output, startup samples, memory samples, versions, and Termatica internal JSON
results are committed under `benchmarks/2026-08-11-v1.9.0-matrix`.

In the equal-content internal renderer comparison, AppKit work measured 4.105
ms p50 and 4.519 ms p95; Metal measured 2.494 ms p50 and 3.605 ms p95. Both had
zero frames above the 60 Hz and 120 Hz work budgets. This is renderer work, not
physical key-to-photon latency. Metal remains opt-in because performance alone
does not complete the physical display, accessibility, Intel, and field gates.

The common benchmark's render-enabled mode permits asynchronous presentation,
so it measures accepted throughput rather than confirmed display completion.
The image workload can be processed faster by rejecting unsupported graphics
controls and therefore does not establish equivalent image rendering. Startup
ends when the child shell writes and syncs a ready marker; it is not first
visible frame. Physical footprint is one post-settle sample and can vary.

## Termatica 1.5.1 focused Unicode and escape result

On 2026-08-11, released v1.5.0 and the v1.5.1 release candidate were each
measured in three independent runs with the same active user config, SF Mono
11, and five repetitions per workload. The table reports the median of those
three run-level results. Higher accepted throughput is better. These are Kitty
benchmark protocol results; render-enabled rows do not prove displayed-frame
completion. Raw artifacts and the extracted series are in
`benchmarks/2026-08-11-unicode-escapes/median-series`.

| Workload | v1.5.0 median | v1.5.1 median | Change |
|---|---:|---:|---:|
| Parser Unicode | 112.8 MiB/s | **121.4 MiB/s** | +7.6% |
| Parser unique graphemes | 87.2 MiB/s | **93.3 MiB/s** | +7.0% |
| Parser long escapes | 215.8 MiB/s | **219.1 MiB/s** | +1.5% |
| Render-enabled Unicode | 109.3 MiB/s | **145.9 MiB/s** | +33.5% |
| Render-enabled unique graphemes | 84.1 MiB/s | **92.1 MiB/s** | +9.5% |
| Render-enabled long escapes | 193.4 MiB/s | **210.3 MiB/s** | +8.7% |

The implementation decodes contiguous valid UTF-8 sequences directly into a
larger batched codepoint buffer, avoids full CSI parameter-array clearing, and
constructs common two-scalar graphemes without intermediate strings. Invalid
and fragmented UTF-8, fragmented OSC 6, and chunk boundaries remain covered by
the decoder and terminal self-tests. A rejected 32-byte OSC/DCS scan experiment
was removed after it regressed long-escape throughput. The three-run series is
retained so the result is not selected from a single favorable sample.

One isolated live-app verification on 2026-08-10 returned:

| Measurement | Result |
|---|---:|
| ASCII parser/model | 174.9 MiB/s |
| Unicode parser/model | 90.7 MiB/s |
| Dense cells/model | 126.7 MiB/s |
| CSI parser/model | 99.9 MiB/s |
| Scrolling region/model | 285.0 MiB/s |
| Offscreen text paint | 312.8 FPS; 3.197 ms p50; 3.511 ms p95 |
| Offscreen image paint | 303.3 FPS; 3.297 ms p50; 3.353 ms p95 |
| Process footprint | 81.1 MiB before; 88.0 MiB after |

That sample used Termatica 1.5.0 build 51, the `custom` config, AppKit,
Monaco 11, and a 60 Hz display. In-app results are configuration- and
machine-specific and should not be compared with the cross-terminal protocol
results below.

## Upstream vtebench PTY throughput

The [Alacritty vtebench](https://github.com/alacritty/vtebench) suite measures
how long a terminal takes to accept workload bytes through its PTY. It does not
measure frame rate, presentation latency, visual correctness, or the time at
which every byte becomes visible. Lower time is better.

The following run used upstream vtebench commit
`ead80032e57dee2e75f0b51f2ea67528647d9944`, its default 10-second limit per
workload, 1 MiB minimum samples, and the same machine as the supplied reference
results. Raw output is `/tmp/termatica-vte-final-20260810a.dat`.

| Workload | Supplied reference avg | Updated Termatica avg | Updated p90 | Change |
|---|---:|---:|---:|---:|
| dense_cells | 15.35 ms | **9.21 ms** | 10 ms | 40.0% lower |
| medium_cells | 16.37 ms | **7.92 ms** | 8 ms | 51.6% lower |
| scrolling | 113.39 ms | **60.66 ms** | 143 ms | 46.5% lower |
| scrolling_bottom_region | 40.30 ms | **24.01 ms** | 64 ms | 40.4% lower |
| scrolling_bottom_small_region | 43.93 ms | **23.87 ms** | 65 ms | 45.7% lower |
| scrolling_fullscreen | 232.68 ms | **104.99 ms** | 181 ms | 54.9% lower |
| scrolling_top_region | 393.33 ms | **24.24 ms** | 64 ms | 93.8% lower |
| scrolling_top_small_region | 42.37 ms | **23.95 ms** | 64 ms | 43.5% lower |
| sync_medium_cells | 12.00 ms | **8.06 ms** | 8 ms | 32.8% lower |
| unicode | 10.11 ms | **6.85 ms** | 7 ms | 32.2% lower |

The optimized implementation rotates physical row indexes for full-screen and
DECSTBM-region scrolling and clears only the reused row. A regression test
checks forward region scrolling and reverse-index row order. The p90 values
show that scrolling still has scheduling-related tail latency; the table does
not claim that variance has been eliminated.

## Cross-terminal method

- Date: 2026-08-10
- Hardware: Apple M4 Mac, 16 GB memory
- OS: macOS 26.5.2, arm64
- Termatica: local 1.5.0 build after the rendering changes in this tree
- Kitty: 0.48.1
- Ghostty: 1.3.1
- Alacritty: 0.17.0
- WezTerm: 20240203-110809-5046fc22
- Rio: 0.5.2
- Font: Monaco 11 where the terminal exposed an isolated command-line setting
- Throughput repetitions: 3
- Startup launches: 5
- Raw output: `/tmp/termatica-all-categories-clean-20260810`

```sh
BENCHMARK_REPETITIONS=3 \
BENCHMARK_TIMEOUT_SECONDS=900 \
BENCHMARK_OUTPUT=/tmp/termatica-all-categories-clean-20260810 \
make benchmark
```

The harness launches a fresh process for each mode. Higher MB/s is better;
lower startup and memory are better. Values are reported by Kitty's
`kitten __benchmark__` protocol.

## Complete throughput matrix

| Mode / workload (MB/s) | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---:|---:|---:|---:|---:|---:|
| Parser ASCII | **309.1** | 113.0 | 89.0 | 127.1 | 34.6 | 126.4 |
| Parser Unicode | **212.1** | 146.4 | 123.6 | 182.5 | 53.8 | 97.1 |
| Parser unique graphemes | **160.0** | 49.0 | 58.5 | 86.4 | 70.1 | 75.1 |
| Parser CSI-heavy | **170.1** | 55.5 | 52.1 | 94.3 | 23.5 | 70.2 |
| Parser long escapes | 287.9 | **327.9** | 93.5 | 286.0 | 299.3 | 154.2 |
| Parser image stream | 296.4 | 287.5 | 74.4 | **418.9** | 248.3 | 182.9 |
| Render ASCII | **314.9** | 115.7 | 108.0 | 153.5 | 34.3 | 231.7 |
| Render Unicode | 205.7 | 62.0 | 162.8 | **208.4** | 38.4 | 5.2 |
| Render unique graphemes | **153.3** | 25.3 | 70.7 | 89.0 | 59.9 | 93.5 |
| Render CSI-heavy | **165.9** | 55.5 | 55.7 | 103.0 | 22.3 | 82.8 |
| Render long escapes | **354.3** | 326.1 | 101.2 | 269.5 | 278.6 | 162.0 |
| Render image stream | 349.3 | 284.4 | 77.6 | **443.9** | 240.8 | 243.8 |
| Scrollback ASCII | **231.6** | 94.4 | 88.9 | 122.9 | 34.0 | 119.1 |
| Scrollback Unicode | **186.6** | 123.9 | 129.1 | 164.5 | 54.2 | 59.9 |
| Scrollback CSI-heavy | **165.2** | 55.4 | 52.5 | 93.4 | 23.8 | 70.1 |
| 15-workload geometric mean | **227.2** | 106.5 | 84.2 | 162.8 | 63.8 | 93.0 |

## Results where another terminal was faster

| Measurement | Faster terminal | Faster result | Termatica | Difference |
|---|---|---:|---:|---:|
| Fresh shell-ready median, 5 launches | Alacritty | **4.658 ms** | 5.837 ms | Alacritty 1.179 ms lower |
| Parser long escapes | Kitty | **327.9 MB/s** | 287.9 MB/s | Kitty 13.9% higher |
| Parser image stream | Alacritty | **418.9 MB/s** | 296.4 MB/s | Alacritty 41.3% higher |
| Render Unicode | Alacritty | **208.4 MB/s** | 205.7 MB/s | Alacritty 1.3% higher |
| Render image stream | Alacritty | **443.9 MB/s** | 349.3 MB/s | Alacritty 27.1% higher |

WezTerm and Ghostty did not lead a throughput row in this particular matrix.
This is a statement about this run, not a general claim about those applications.

The Alacritty image row must not be read as evidence that Alacritty displayed
the same image. The input contains terminal graphics controls; a terminal can
increase reported throughput by rejecting or discarding an unsupported
protocol. Visual equivalence was not instrumented by this harness.

A separate seven-repetition confirmation run of Unicode, long escapes, and
images was written to `/tmp/termatica-losses-confirm-20260810`. In that narrower
run Termatica led rendered Unicode (205.5 versus Alacritty 187.1 MB/s), Kitty
led long escapes by 1.9% or less, and Alacritty retained both image-stream
throughput leads. The complete matrix above remains the primary result; the
confirmation is reported to show run-to-run variability rather than replacing
unfavourable primary measurements.

## Startup and memory

Startup is process launch until the benchmark child shell writes and fsyncs a
ready file. It is not first visible frame. Memory is one post-settle physical
footprint sample and varies with macOS caching and compression.

| Terminal | Shell-ready median | Physical footprint | App allocation |
|---|---:|---:|---:|
| Termatica | 5.837 ms | **25.9 MiB** | **1,208 KiB** |
| Kitty | 5.533 ms | 115.6 MiB | 160,080 KiB |
| Ghostty | 5.037 ms | 78.0 MiB | 63,484 KiB |
| Alacritty | **4.658 ms** | 69.0 MiB | 14,328 KiB |
| WezTerm | 5.701 ms | 45.4 MiB | 259,840 KiB |
| Rio | 4.712 ms | 42.1 MiB | 41,992 KiB |

## macOS Terminal boundary

The automated final harness did not include macOS Terminal because it cannot
apply the same isolated command-line configuration. A separate same-day run
using the user's Terminal profile produced a 68.5 MB/s geometric mean and no
throughput row above Termatica. Those values are not included in the normalized
matrix because the profile and launch controls were different. Terminal's
profiles, window groups, marks/bookmarks, AppleScript integration, and selectable
legacy encodings remain functional differences, not benchmark results.

## Interpretation limits

`kitten __benchmark__` is a useful common workload, but render mode permits
asynchronous presentation and does not measure photons reaching the display.
The results do not measure first visible frame, GPU utilization, resize
smoothness, electrical power, accessibility, correctness, protocol coverage,
or subjective TUI behavior. Correctness is checked separately by the decoder,
terminal, renderer, real-PTY, and sanitizer gates.

## Four-pane stream regression test

Run `make -s benchmark-stream`. The harness seeds four AppKit terminal views
with 6,000 lines each. It alternates 256 partial ANSI updates between them,
including Unicode, tool status text, colored diffs, scrolling, resizes and
synthetic input. It compares the incremental result with a full snapshot
after each echo and checks row reuse and retained history. The two p95
values measure decoding through snapshot construction, and key mapping
through simulated immediate echo and snapshot construction. They exclude
rendering, compositor delay, real PTY round trips and model generation.

`make check` requires a p95 below the 120 Hz frame budget for each of those
stages and reuse of the untouched first row for at least 224 of 256 updates.
For a dedicated machine with stable load, save a baseline and apply the
stricter 5% limit to a subsequent run.

```sh
make -s benchmark-stream > build/baseline.json
make -s benchmark-stream > build/current.json
python3 scripts/check-performance.py build/current.json --baseline build/baseline.json
```

For live launch diagnostics, set `TERMATICA_VERBOSE=1` on a fresh process.
The first frame log records submission to the backend. Key timing records
the next submission within 100 ms, which can include unrelated output.
Neither is a timestamp for the display presenting a pixel.

## 1.15 development comparison

This single Apple Silicon development run used three repetitions of
Kitty's ASCII, Unicode and CSI workloads, five launches per terminal and
one memory sample. The command was
`BENCHMARK_REPETITIONS=3 BENCHMARK_CASES="ascii unicode csi" scripts/benchmark-terminals.sh`.
Throughput uses the parser mode and the units printed by Kitty.
Startup measures median time to the Python child probe. It includes
launcher and shell differences. Termatica configuration is prepared
before timing starts. Footprint is the sampled process from vmmap and
excludes separate helper processes.

| Terminal | Startup ms | Footprint MiB | ASCII MB/s | Unicode MB/s | CSI MB/s |
|---|---:|---:|---:|---:|---:|
| Termatica 1.15 development | 87.1 | 52.3 | 87.7 | 79.6 | 49.3 |
| Kitty 0.48.1 | 30.6 | 74.9 | 51.2 | 73.6 | 25.6 |
| Ghostty 1.3.1 | 35.4 | 69.0 | 21.6 | 23.6 | 16.6 |
| Alacritty 0.17.0 | 37.6 | 64.1 | 37.9 | 50.2 | 31.9 |
| WezTerm 20240203 | 41.1 | 49.3 | 12.1 | 19.5 | 7.6 |
| Rio 0.5.2 | 22.5 | 46.5 | 23.4 | 19.8 | 17.0 |

This run preceded the final adaptive buffer and scrollback fixes. Machine
load varied considerably. The run identifies startup as an area for more
work. It does not establish a speedup over 1.14.21 or predict frame rates.

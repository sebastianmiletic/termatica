# AppKit and Metal on Apple M4

We compared local universal builds of Termatica 1.17.0 and 1.18.0 on
one 16 GB Mac running macOS 27.0. Both used Monaco 11. The test verified
its renderer through launch logs. Each row reports medians across three
fresh sessions. Versions alternated launch order within each pair.
The renderer groups ran at different times on a busy Mac. Treat small
differences and especially power comparisons across groups with caution.

## Scrolling

| Renderer | Output | Version | Idle MiB | Loaded MiB | Active CPU | Active mW |
|---|---|---|---:|---:|---:|---:|
| AppKit | [repeating](appkit-repeating.json) | 1.17 | 59.5 | 189.1 | 16.96% | 128.5 |
| AppKit | [repeating](appkit-repeating.json) | 1.18 | 52.8 | 90.3 | 3.38% | 17.4 |
| AppKit | [changing](appkit-changing.json) | 1.17 | 53.7 | 190.5 | 12.49% | 183.5 |
| AppKit | [changing](appkit-changing.json) | 1.18 | 52.8 | 184.5 | 9.33% | 127.6 |
| Metal | [repeating](metal-repeating.json) | 1.17 | 56.6 | 121.9 | 12.19% | 58.1 |
| Metal | [repeating](metal-repeating.json) | 1.18 | 56.9 | 63.8 | 2.71% | 18.2 |
| Metal | [changing](metal-changing.json) | 1.17 | 56.6 | 121.2 | 11.68% | 64.1 |
| Metal | [changing](metal-changing.json) | 1.18 | 56.7 | 117.6 | 11.96% | 60.1 |

The first AppKit implementation kept full-row drawing when glow was
active. In that [initial changing-output test](before-glow.json), median
power rose from 106.4 to 131.4 mW and memory rose from 157 to 162 MiB.
We then added support for partial redraws with glow, including adjacent
glyphs in the paint operation, and repeated all three pairs for that case.
The repeated-output tests and Metal tests use the earlier build. They
exercise the unchanged-frame and Metal paths.

The original probe prints the same colored line 9,600 times. After the
viewport fills, many complete frames look identical. The changing probe
numbers every line, forcing visible updates. Neither represents all
interactive sessions. Both issue 100 initial cursor reports, then 600
bursts of 16 lines and a report at a target interval of 8.3 ms.

Memory is the terminal process's physical footprint immediately after the
last response. CPU is a percentage of one core. Power uses the process
energy counter over the active interval. It excludes other processes and
does not establish whole-system battery life. Launch, idle and reply
measurements in the raw files reflect variable background load.

## Scrollback storage

Each pane model held 6,000 rows with color changes, emoji and CJK
characters. These [single runs](models.json) cover memory in the
benchmark process, excluding live windows, shells and GPU surfaces.
Run `build/TermaticaBenchmark --benchmark-stream 16` after building the harness.

| Models | 1.17 MiB | 1.18 MiB |
|---|---:|---:|
| 1 | 12.6 | 10.5 |
| 4 | 21.4 | 14.7 |
| 16 | 57.0 | 30.1 |

## Echo timing

An [initial series](keys-build.json) overlapped a local compilation.
We repeated the entire series after compilation. Only the second
series contributes to this table.

The [key samples](keys.json) use a synthetic key event, zsh and a raw
PTY running cat. Entries below summarize 60-key runs, with separate
medians of each run's median and p95. AppKit measures drawing completion.
Metal measures the OS drawable presentation timestamp. Compare versions
within a renderer only. These endpoints cannot rank physical display latency.

| Endpoint | Version | Completed runs | Median ms | P95 ms |
|---|---|---:|---:|---:|
| AppKit drawing | 1.17 | 3/3 | 0.52 | 0.95 |
| AppKit drawing | 1.18 | 3/3 | 0.26 | 0.70 |
| Metal presentation | 1.17 | 2/3 | 38.37 | 55.41 |
| Metal presentation | 1.18 | 3/3 | 37.89 | 52.68 |

One 1.17 Metal run timed out at the fourth key. The summary includes
only completed runs. All three 1.18 Metal runs completed. The small
change in median presentation time is within observed variation.
These results do not establish a reliable reduction in screen latency.

## Reproduce

Build each checkout with `make release benchmark-harness`. Set BASE to
the previous app path and run the following in the newer checkout.

~~~sh
for renderer in appkit metal; do
  python3 scripts/benchmark-session.py "$renderer-repeating.json" --baseline "$BASE" \
    --only baseline termatica --renderer "$renderer" --idle 2
  python3 scripts/benchmark-session.py "$renderer-changing.json" --baseline "$BASE" \
    --only baseline termatica --renderer "$renderer" --idle 2 --changing
  python3 scripts/check-session.py "$renderer-changing.json"
done
~~~

For key timing, run `make benchmark-key` in each checkout three times,
alternating which build starts first. Keep the test window visible.

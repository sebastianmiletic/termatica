# Adaptive rendering on Apple M4

Termatica 1.18.0 and 1.19.0 ran on the same 16 GB Mac, macOS 27.0,
60 Hz built-in display, AC power. Each pair ran in alternating order
across three rounds. The renderer groups ran at different times.
System load and CPU power states varied. All rows show medians.

## Changing output

| Renderer | Lines | Version | Loaded MiB | After 1 s | CPU | Power | Reply p95 |
|---|---:|---|---:|---:|---:|---:|---:|
| [Metal](metal.json) | 9,600 | 1.18 | 106.8 | 106.8 | 6.84% | 100.3 mW | 0.222 ms |
| [Metal](metal.json) | 9,600 | 1.19 | 113.5 | 113.5 | 2.55% | 21.0 mW | 0.238 ms |
| [AppKit](appkit.json) | 9,600 | 1.18 | 184.2 | 184.2 | 8.11% | 89.7 mW | 0.186 ms |
| [AppKit](appkit.json) | 9,600 | 1.19 | 182.7 | 158.6 | 3.25% | 33.5 mW | 0.187 ms |
| [Metal](history.json) | 60,600 | 1.18 | 122.0 | 122.0 | 9.11% | 149.9 mW | 0.529 ms |
| [Metal](history.json) | 60,600 | 1.19 | 100.1 | 100.1 | 5.21% | 70.8 mW | 0.521 ms |

Each fresh session requested Monaco 11 and used a native child under
zsh -f. After 100 status requests the child sent 600 bursts of numbered,
colored lines, requesting a cursor reply after each burst. Bursts target
8.3 ms apart. The usual 16 lines per burst become 101 in the long test,
enough to wrap the 60,000-line history ring. Reply times measure PTY
responses. The terminal can respond before the next frame appears.

We measured macOS physical footprint immediately after the last reply
and again one second later. Only the first sample counts as loaded memory.
CPU is a percentage of one core. Power comes from the process energy counter
during the active workload. Display, shell and WindowServer costs are outside
that counter. These readings cannot establish battery runtime.

After three sustained intervals, 1.19 caps live log redraws at 30 per
second above 400 lines/s and 12 per second at 1,000 lines/s or more.
This deliberately shows fewer intermediate frames. It preserves the
normal input path and excludes alternate-screen apps. The opt-out is
`t c set appearance.adaptiveOutput off`.

In the standard test, Metal's loaded footprint increased despite the
smaller history representation. The full-history test shows a larger
benefit from packing text. System graphics allocations fluctuate, and
neither test demonstrates a loaded footprint under 80 MiB.

## Typing

| Endpoint | Version | Completed | Median | P95 | GPU finished | After GPU |
|---|---|---:|---:|---:|---:|---:|
| AppKit drawing | 1.18 | 3/3 | 0.26 | 0.50 | — | — |
| AppKit drawing | 1.19 | 3/3 | 0.25 | 0.46 | — | — |
| Metal presentation | 1.18 | 3/3 | 39.53 | 40.45 | — | — |
| Metal presentation | 1.19 | 3/3 | 20.38 | 39.53 | 0.88 | 19.47 |

Times are milliseconds. The [raw runs](keys.json) report 60 synthetic
keystrokes per completed round, 25 ms apart after each echo. Each key
passes through the terminal input handler, a raw PTY and cat. AppKit stops
at the end of drawing. Metal uses the OS drawable presentation timestamp.
Neither measures physical switch-to-pixel latency. Compare versions within
one renderer. The table shows medians of the per-run percentiles.
GPU columns split the Metal path at GPU completion and report independent
medians, which need not sum to the total.

Metal can present small interactive updates without waiting for vertical
sync. This can cause tearing. Use `t c set appearance.metalPresentation synchronized`
to keep sync enabled. Ordinary output stays synchronized.

## Metal presentation modes

After adding an optional immediate mode, we ran a separate
[three-round comparison](modes.json) on the same Mac. Each mode ran
first once. These numbers summarize 180 echoes per mode.

| Mode | Median ms | P95 ms |
|---|---:|---:|
| Adaptive | 14.18 | 23.18 |
| Immediate | 14.94 | 25.07 |
| Synchronized | 21.83 | 35.24 |

Adaptive remains the default for Metal. Immediate disables vertical sync
even during scrolling, increasing the risk of tearing without a consistent
latency advantage here. Both reached a median under 16 ms in this series.
The earlier version comparison and individual rounds show that result
does not hold consistently. None demonstrated sub-16 ms p95.

## Reproduce

Build both versions with `make release benchmark-harness`.
Set BASE to the previous application bundle and run from the 1.19 checkout.

~~~sh
for renderer in metal appkit; do
  python3 scripts/benchmark-session.py "$renderer.json" --renderer "$renderer" \
    --baseline "$BASE" --only baseline termatica --changing --rounds 3 --idle 2
  python3 scripts/check-session.py "$renderer.json"
done
python3 scripts/benchmark-session.py history.json --full-history --renderer metal \
  --baseline "$BASE" --only baseline termatica --changing --rounds 3 --idle 2
~~~

Run `make benchmark-key` in each checkout three times with fresh benchmark
settings. Alternate launch order and leave the test window visible.


To compare modes, set `TERMATICA_CONFIG_DIR` to a temporary directory.
Use `build/Termatica.app/Contents/MacOS/t c set appearance.metalPresentation immediate`
and run `build/TermaticaBenchmark --benchmark-key metal` with the same
environment. Repeat for `adaptive` and `synchronized`, rotating the order.

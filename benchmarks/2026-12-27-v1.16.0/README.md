# Apple M4 throughput comparison

Termatica 1.16.0 on macOS 27.0 (26A428), 16 GB, Monaco 11 requested.
Kitty 0.48.1’s kitten driver ran six workloads in parser and render-enabled
modes with three repetitions each. Each round launched fresh processes
and rotated which terminal started first. [Versions](run-1/manifest.tsv)

## First two rounds

The first two rounds were selected before testing to match the [previous
24 measurements](../2026-12-27-v1.15.1). A separate development pilot
preceded these five rounds and is excluded from both tables.

| Terminal | Parser | Render enabled | Overall | Wins |
|---|---:|---:|---:|---:|
| Termatica | 293.1 | 294.8 | **294.0** | 24/24 |
| Alacritty | 151.9 | 179.5 | **165.1** | 0/24 |
| Kitty | 125.4 | 105.6 | **115.1** | 0/24 |
| Ghostty | 80.4 | 85.9 | **83.1** | 0/24 |
| Rio | 86.0 | 63.4 | **73.8** | 0/24 |
| WezTerm | 79.1 | 67.8 | **73.2** | 0/24 |

## All five rounds

| Terminal | Parser | Render enabled | Overall | Wins |
|---|---:|---:|---:|---:|
| Termatica | 295.5 | 296.8 | **296.2** | 60/60 |
| Alacritty | 150.9 | 180.3 | **165.0** | 0/60 |
| Kitty | 125.3 | 118.0 | **121.6** | 0/60 |
| Ghostty | 80.5 | 87.6 | **84.0** | 0/60 |
| Rio | 85.2 | 78.7 | **81.9** | 0/60 |
| WezTerm | 78.0 | 67.2 | **72.4** | 0/60 |

Rates are geometric means in MB/s. A win requires a strictly higher rate
than every other terminal in that row. The driver measures accepted output.
Rendering may continue asynchronously. Window geometry, font fallback,
system load and scheduling can affect results. Some render-enabled rates
vary substantially between rounds. All values are retained.

## Individual results

### [Run 1](run-1/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **330.3** | 104.1 | 73.6 | 113.5 | 34.6 | 100.7 |
| parser | Unicode | **292.0** | 142.1 | 129.0 | 163.9 | 54.7 | 86.1 |
| parser | Unique graphemes | **183.5** | 47.2 | 69.7 | 91.3 | 76.3 | 69.2 |
| parser | CSI-heavy | **144.0** | 55.2 | 50.2 | 98.2 | 23.9 | 60.7 |
| parser | Long escapes | **522.1** | 317.3 | 95.8 | 216.8 | 297.9 | 105.6 |
| parser | Image stream | **475.5** | 280.1 | 74.4 | 356.3 | 246.3 | 108.2 |
| render | ASCII | **293.4** | 108.0 | 79.1 | 149.7 | 34.2 | 97.4 |
| render | Unicode | **278.8** | 37.8 | 154.1 | 220.1 | 37.9 | 5.7 |
| render | Unique graphemes | **185.6** | 20.5 | 80.0 | 107.9 | 59.2 | 93.8 |
| render | CSI-heavy | **149.1** | 55.4 | 51.3 | 105.3 | 20.1 | 84.8 |
| render | Long escapes | **515.1** | 328.0 | 102.6 | 194.9 | 259.9 | 114.7 |
| render | Image stream | **524.1** | 298.2 | 74.9 | 440.8 | 260.1 | 113.6 |

### [Run 2](run-2/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **289.2** | 112.7 | 91.3 | 106.6 | 33.6 | 92.9 |
| parser | Unicode | **295.4** | 148.7 | 124.1 | 156.0 | 54.8 | 89.0 |
| parser | Unique graphemes | **185.8** | 46.1 | 71.0 | 91.1 | 75.7 | 68.5 |
| parser | CSI-heavy | **148.1** | 70.8 | 53.9 | 97.3 | 23.5 | 60.3 |
| parser | Long escapes | **531.4** | 299.5 | 96.1 | 216.7 | 298.8 | 105.3 |
| parser | Image stream | **509.4** | 269.6 | 73.9 | 366.1 | 243.0 | 110.0 |
| render | ASCII | **321.8** | 110.6 | 82.2 | 149.5 | 33.0 | 107.2 |
| render | Unicode | **290.5** | 145.9 | 156.6 | 209.6 | 40.2 | 5.6 |
| render | Unique graphemes | **185.8** | 48.1 | 81.1 | 105.3 | 51.6 | 107.0 |
| render | CSI-heavy | **148.7** | 55.3 | 49.7 | 102.7 | 20.8 | 88.6 |
| render | Long escapes | **523.5** | 327.0 | 100.4 | 229.2 | 276.8 | 111.6 |
| render | Image stream | **520.8** | 301.5 | 80.8 | 449.0 | 227.6 | 114.5 |

### [Run 3](run-3/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **287.6** | 102.4 | 75.4 | 106.1 | 32.3 | 92.1 |
| parser | Unicode | **294.5** | 145.1 | 135.2 | 160.4 | 53.4 | 81.4 |
| parser | Unique graphemes | **185.5** | 47.7 | 69.4 | 90.0 | 74.7 | 67.9 |
| parser | CSI-heavy | **147.7** | 55.4 | 51.6 | 89.7 | 23.2 | 60.2 |
| parser | Long escapes | **528.3** | 327.3 | 96.4 | 219.5 | 284.0 | 104.7 |
| parser | Image stream | **508.1** | 267.9 | 73.9 | 360.0 | 249.3 | 113.8 |
| render | ASCII | **331.1** | 114.9 | 78.4 | 145.6 | 33.6 | 100.6 |
| render | Unicode | **286.1** | 147.6 | 172.0 | 216.0 | 41.0 | 5.6 |
| render | Unique graphemes | **184.4** | 47.5 | 80.2 | 105.3 | 52.6 | 105.2 |
| render | CSI-heavy | **146.6** | 55.3 | 52.3 | 103.3 | 19.6 | 84.3 |
| render | Long escapes | **523.9** | 325.8 | 104.3 | 240.4 | 257.9 | 103.1 |
| render | Image stream | **527.7** | 284.5 | 75.3 | 308.5 | 220.0 | 108.7 |

### [Run 4](run-4/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **337.8** | 116.2 | 79.4 | 109.5 | 34.9 | 93.7 |
| parser | Unicode | **294.1** | 146.3 | 123.1 | 157.0 | 55.2 | 82.9 |
| parser | Unique graphemes | **184.5** | 48.7 | 69.9 | 88.8 | 75.3 | 67.3 |
| parser | CSI-heavy | **148.8** | 54.7 | 48.1 | 91.2 | 20.1 | 60.2 |
| parser | Long escapes | **515.4** | 326.4 | 101.1 | 218.8 | 299.3 | 92.1 |
| parser | Image stream | **527.2** | 299.9 | 79.9 | 368.8 | 246.2 | 105.8 |
| render | ASCII | **314.6** | 113.7 | 85.4 | 141.5 | 34.3 | 109.6 |
| render | Unicode | **282.3** | 146.2 | 165.6 | 201.3 | 45.6 | 151.2 |
| render | Unique graphemes | **187.3** | 48.4 | 82.6 | 104.1 | 54.1 | 108.2 |
| render | CSI-heavy | **147.7** | 55.5 | 52.1 | 105.2 | 19.3 | 86.8 |
| render | Long escapes | **508.5** | 326.1 | 107.1 | 291.6 | 265.5 | 106.3 |
| render | Image stream | **510.8** | 299.5 | 78.9 | 435.2 | 221.1 | 110.4 |

### [Run 5](run-5/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **321.3** | 110.6 | 84.0 | 111.5 | 33.0 | 100.1 |
| parser | Unicode | **289.5** | 143.9 | 127.2 | 164.0 | 54.5 | 87.2 |
| parser | Unique graphemes | **186.0** | 46.5 | 69.7 | 91.6 | 70.1 | 71.0 |
| parser | CSI-heavy | **149.3** | 55.2 | 50.8 | 90.6 | 24.1 | 60.3 |
| parser | Long escapes | **523.9** | 326.8 | 99.4 | 230.3 | 284.6 | 106.1 |
| parser | Image stream | **519.7** | 282.0 | 79.0 | 356.5 | 244.2 | 112.9 |
| render | ASCII | **348.7** | 108.9 | 81.0 | 147.2 | 33.9 | 115.3 |
| render | Unicode | **294.5** | 146.4 | 171.9 | 221.4 | 38.3 | 149.4 |
| render | Unique graphemes | **185.6** | 47.5 | 81.2 | 106.8 | 61.6 | 103.2 |
| render | CSI-heavy | **149.2** | 55.4 | 52.8 | 105.5 | 20.3 | 82.8 |
| render | Long escapes | **527.2** | 325.3 | 107.3 | 257.0 | 262.0 | 105.6 |
| render | Image stream | **513.6** | 300.5 | 79.2 | 452.8 | 220.0 | 113.7 |

## Reproduce

Use a separate Monaco 11 profile and run the following command with all
six apps installed in Applications.

~~~sh
termatica bench full
~~~

Logs omit terminal control sequences. From the repository root, verify
the published rates against the logs and recompute the two tables.

~~~sh
python3 scripts/check-matrix.py benchmarks/2026-12-27-v1.16.0/run-{1,2}
python3 scripts/check-matrix.py benchmarks/2026-12-27-v1.16.0/run-*
~~~

## Separate responsiveness checks

Two local comparisons alternated 1.15.1 and 1.16.0 on this Mac. Each used
ten warm launches per version after one warmup, running /bin/echo READY
in a temporary configuration with launch updates off. Frame time runs
from the app's startup clock to its first submitted frame. The stream
test reports the median of five four-pane harness runs per version.

| Median | 1.15.1 | 1.16.0 |
|---|---:|---:|
| First frame, during package checks | 90.27 ms | 92.66 ms |
| First frame, after package checks | 94.88 ms | 91.15 ms |
| Synthetic echo p95, during checks | 16.04 µs | 16.33 µs |
| Synthetic echo p95, after checks | 16.37 µs | 16.21 µs |

The differences changed direction between comparisons. These results
do not establish a consistent startup or input latency improvement.
Synthetic echo timing excludes hardware and physical display latency.

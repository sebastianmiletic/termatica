# Apple M4 throughput comparison

Termatica 1.17.0 on macOS 27.0 (26A428), 16 GB, Monaco 11 requested.
Kitty 0.48.1’s kitten driver ran six workloads in parser and render-enabled
modes with three repetitions each. Each round launched fresh processes
and rotated which terminal started first. [Versions](run-1/manifest.tsv)

[Startup, power, memory and responsiveness](SESSION.md)

## First two rounds

The first two rounds are included to match the [previous
24 measurements](../2026-12-27-v1.16.0). The full five-round result
below includes all 60 observations from the first complete round at
each rotation. Alacritty timed out during the second rotation. We kept
the first round, reran all six apps at the interrupted rotation and
completed the remaining rotations. The partial comparison is linked
below and excluded from the means because one peer timed out.

[Incomplete round manifest](incomplete-1/manifest.tsv) · [Available rates](incomplete-1/matrix.tsv)


| Terminal | Parser | Render enabled | Overall | Wins |
|---|---:|---:|---:|---:|
| Termatica | 137.5 | 140.2 | **138.8** | 23/24 |
| Kitty | 63.4 | 63.6 | **63.5** | 1/24 |
| Alacritty | 49.7 | 62.5 | **55.7** | 0/24 |
| Ghostty | 30.3 | 39.2 | **34.5** | 0/24 |
| Rio | 25.3 | 27.8 | **26.5** | 0/24 |
| WezTerm | 28.1 | 23.6 | **25.7** | 0/24 |

## All five rounds

| Terminal | Parser | Render enabled | Overall | Wins |
|---|---:|---:|---:|---:|
| Termatica | 147.1 | 153.5 | **150.3** | 58/60 |
| Kitty | 75.8 | 60.3 | **67.6** | 2/60 |
| Alacritty | 58.3 | 73.1 | **65.3** | 0/60 |
| Ghostty | 36.4 | 38.6 | **37.5** | 0/60 |
| Rio | 32.5 | 34.2 | **33.3** | 0/60 |
| WezTerm | 30.3 | 24.5 | **27.3** | 0/60 |

Rates are geometric means in MB/s. A win requires a strictly higher rate
than every other terminal in that row. The driver measures accepted output.
Rendering may continue asynchronously. Window geometry, font fallback,
system load and scheduling can affect results. Some render-enabled rates
vary substantially between rounds. All values are retained.

## Individual results

### [Run 1](run-1/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **145.2** | 62.0 | 30.0 | 42.9 | 11.5 | 19.6 |
| parser | Unicode | **112.7** | 79.8 | 39.7 | 52.4 | 19.3 | 14.5 |
| parser | Unique graphemes | **71.1** | 19.7 | 18.4 | 31.6 | 25.9 | 14.5 |
| parser | CSI-heavy | **56.1** | 28.7 | 19.6 | 32.2 | 7.0 | 16.2 |
| parser | Long escapes | **158.2** | 141.1 | 36.9 | 78.8 | 91.6 | 30.3 |
| parser | Image stream | **147.5** | 137.8 | 27.6 | 107.1 | 98.9 | 38.3 |
| render | ASCII | **170.0** | 58.7 | 48.0 | 54.6 | 12.5 | 47.0 |
| render | Unicode | **133.8** | 77.7 | 60.4 | 71.2 | 14.1 | 54.5 |
| render | Unique graphemes | **71.2** | 19.6 | 28.8 | 34.6 | 16.4 | 38.0 |
| render | CSI-heavy | **55.5** | 22.3 | 20.9 | 36.0 | 6.6 | 30.6 |
| render | Long escapes | **166.7** | 128.2 | 39.7 | 63.0 | 86.8 | 39.7 |
| render | Image stream | 154.6 | **161.1** | 29.3 | 122.1 | 90.6 | 42.2 |

### [Run 2](run-2/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **247.7** | 56.2 | 38.5 | 48.7 | 15.6 | 38.4 |
| parser | Unicode | **172.6** | 87.8 | 52.4 | 63.0 | 24.2 | 29.9 |
| parser | Unique graphemes | **109.5** | 21.5 | 31.7 | 28.5 | 29.9 | 24.5 |
| parser | CSI-heavy | **87.6** | 35.1 | 20.1 | 18.0 | 7.4 | 20.9 |
| parser | Long escapes | **269.3** | 162.5 | 40.2 | 61.7 | 77.0 | 38.6 |
| parser | Image stream | **270.8** | 128.8 | 26.9 | 120.3 | 102.1 | 39.0 |
| render | ASCII | **233.0** | 66.8 | 55.3 | 62.9 | 13.8 | 41.3 |
| render | Unicode | **186.2** | 88.9 | 74.4 | 75.4 | 13.3 | 1.9 |
| render | Unique graphemes | **110.3** | 21.6 | 36.6 | 37.7 | 16.5 | 23.5 |
| render | CSI-heavy | **88.0** | 26.1 | 26.2 | 38.8 | 7.0 | 14.4 |
| render | Long escapes | **241.9** | 181.4 | 49.8 | 88.0 | 90.0 | 32.5 |
| render | Image stream | **243.5** | 176.5 | 32.6 | 157.0 | 104.8 | 49.2 |

### [Run 3](run-3/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **227.4** | 81.6 | 30.7 | 14.9 | 13.4 | 19.7 |
| parser | Unicode | **177.2** | 108.2 | 30.3 | 29.5 | 19.5 | 25.4 |
| parser | Unique graphemes | **106.4** | 27.6 | 18.9 | 24.6 | 26.9 | 22.4 |
| parser | CSI-heavy | **78.6** | 31.6 | 14.3 | 27.3 | 8.2 | 21.5 |
| parser | Long escapes | **269.1** | 247.6 | 30.5 | 54.5 | 98.5 | 38.8 |
| parser | Image stream | **276.2** | 223.6 | 24.7 | 95.3 | 105.2 | 40.6 |
| render | ASCII | **220.9** | 80.4 | 35.1 | 54.9 | 13.8 | 64.4 |
| render | Unicode | **174.5** | 25.3 | 37.3 | 67.9 | 12.5 | 77.4 |
| render | Unique graphemes | **112.0** | 8.9 | 19.5 | 27.9 | 16.9 | 56.7 |
| render | CSI-heavy | **77.6** | 27.6 | 12.9 | 36.8 | 6.5 | 44.7 |
| render | Long escapes | **254.2** | 233.5 | 20.8 | 82.0 | 79.1 | 52.9 |
| render | Image stream | **283.7** | 227.4 | 18.1 | 139.7 | 83.8 | 57.0 |

### [Run 4](run-4/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **165.8** | 73.6 | 70.1 | 85.3 | 13.6 | 59.9 |
| parser | Unicode | **135.6** | 98.3 | 101.2 | 112.5 | 20.6 | 51.2 |
| parser | Unique graphemes | **83.7** | 22.2 | 50.4 | 58.7 | 29.7 | 42.0 |
| parser | CSI-heavy | **66.0** | 35.8 | 33.4 | 54.2 | 8.8 | 35.3 |
| parser | Long escapes | **215.8** | 198.5 | 57.2 | 112.8 | 103.5 | 55.8 |
| parser | Image stream | **218.0** | 197.9 | 37.4 | 190.8 | 104.5 | 60.0 |
| render | ASCII | **196.6** | 73.5 | 65.2 | 92.4 | 13.2 | 74.5 |
| render | Unicode | **152.2** | 93.2 | 86.0 | 95.8 | 17.3 | 3.1 |
| render | Unique graphemes | **85.8** | 21.9 | 43.5 | 47.9 | 17.4 | 55.0 |
| render | CSI-heavy | **66.5** | 27.9 | 30.0 | 46.9 | 6.2 | 39.0 |
| render | Long escapes | **214.4** | 191.5 | 48.9 | 109.3 | 78.3 | 52.4 |
| render | Image stream | **212.7** | 198.6 | 29.9 | 169.0 | 105.3 | 50.1 |

### [Run 5](run-5/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **224.6** | 89.2 | 68.4 | 72.1 | 17.5 | 52.2 |
| parser | Unicode | **173.3** | 115.5 | 94.3 | 96.7 | 25.4 | 42.6 |
| parser | Unique graphemes | **98.5** | 29.4 | 46.3 | 54.1 | 34.0 | 34.3 |
| parser | CSI-heavy | **78.3** | 33.3 | 33.2 | 51.0 | 10.9 | 26.9 |
| parser | Long escapes | 221.6 | **247.3** | 57.4 | 108.6 | 129.6 | 49.1 |
| parser | Image stream | **238.7** | 237.8 | 40.3 | 196.3 | 116.2 | 54.6 |
| render | ASCII | **231.4** | 75.1 | 67.9 | 102.2 | 16.6 | 83.1 |
| render | Unicode | **180.2** | 27.7 | 107.1 | 110.9 | 21.5 | 3.1 |
| render | Unique graphemes | **112.0** | 9.7 | 49.0 | 62.4 | 20.2 | 43.0 |
| render | CSI-heavy | **88.2** | 22.8 | 33.1 | 59.1 | 7.9 | 37.0 |
| render | Long escapes | **300.8** | 171.0 | 52.5 | 148.6 | 99.5 | 48.5 |
| render | Image stream | **288.1** | 176.4 | 37.9 | 236.3 | 115.4 | 52.5 |

## Reproduce

Use a separate Monaco 11 profile and run the following command with all
six apps installed in Applications.

~~~sh
termatica bench full
~~~

Logs omit terminal control sequences. From the repository root, verify
the published rates against the logs and recompute the two tables.

~~~sh
python3 scripts/check-matrix.py benchmarks/2026-12-28-v1.17.0/run-{1,2}
python3 scripts/check-matrix.py benchmarks/2026-12-28-v1.17.0/run-*
~~~

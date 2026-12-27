# Terminal throughput on Apple M4

Two fresh comparisons on one Apple M4 Mac with 16 GB of memory, macOS 27.0
(build 26A428), Monaco 11 requested and three repetitions per workload.
The date in the directory uses UTC. Each run used Kitty 0.48.1's kitten
driver against six isolated terminal processes. The first run used the
comparison script directly and the second used the bundled CLI. The
[manifest](run-2/manifest.tsv) lists app versions.

| Terminal | Parser | Render enabled | Overall | Wins |
|---|---:|---:|---:|---:|
| Termatica | 201.3 | 191.2 | **196.2** | 14/24 |
| Alacritty | 154.5 | 180.6 | **167.1** | 6/24 |
| Kitty | 129.1 | 102.8 | **115.2** | 4/24 |
| Rio | 84.3 | 84.6 | **84.4** | 0/24 |
| Ghostty | 79.0 | 85.1 | **82.0** | 0/24 |
| WezTerm | 80.2 | 70.3 | **75.1** | 0/24 |

All rates are MB/s as printed by the driver. Parser mode requests synchronized
output. Render-enabled mode permits asynchronous drawing. Neither waits for
every frame to reach the display. Overall is the geometric mean of the 24
rates printed by the driver. Wins count
the highest rate for each of 12 tests in each run. Timing varies with machine
load, fonts and window geometry. These numbers make no claim about latency,
startup, energy or memory.

## Individual results

### [Run 1](run-1/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **250.9** | 108.2 | 78.6 | 110.3 | 34.4 | 98.6 |
| parser | Unicode | **245.6** | 146.4 | 124.6 | 158.8 | 55.0 | 84.9 |
| parser | Unique graphemes | **171.4** | 49.1 | 70.1 | 92.3 | 76.0 | 70.1 |
| parser | CSI-heavy | **139.1** | 73.7 | 49.7 | 95.8 | 24.4 | 59.4 |
| parser | Long escapes | 177.6 | **327.2** | 97.2 | 219.9 | 307.4 | 98.1 |
| parser | Image stream | 242.8 | 270.7 | 69.1 | **368.4** | 245.8 | 98.8 |
| render | ASCII | **222.5** | 110.0 | 77.0 | 138.0 | 33.6 | 105.7 |
| render | Unicode | 199.4 | 18.3 | 150.5 | **213.8** | 40.8 | 5.7 |
| render | Unique graphemes | **136.5** | 21.7 | 80.8 | 105.9 | 62.2 | 106.5 |
| render | CSI-heavy | **129.3** | 75.3 | 50.4 | 104.6 | 20.9 | 85.1 |
| render | Long escapes | 246.9 | **326.6** | 96.1 | 215.7 | 276.3 | 109.7 |
| render | Image stream | 244.6 | 298.8 | 73.8 | **441.5** | 226.2 | 118.9 |

### [Run 2](run-2/matrix.tsv)

| Mode | Workload | Termatica | Kitty | Ghostty | Alacritty | WezTerm | Rio |
|---|---|---:|---:|---:|---:|---:|---:|
| parser | ASCII | **243.9** | 108.8 | 79.3 | 120.7 | 35.0 | 96.6 |
| parser | Unicode | **199.0** | 147.3 | 128.6 | 165.0 | 55.9 | 82.7 |
| parser | Unique graphemes | **170.0** | 48.5 | 70.0 | 90.0 | 75.3 | 68.5 |
| parser | CSI-heavy | **144.5** | 55.7 | 50.4 | 95.6 | 23.6 | 60.9 |
| parser | Long escapes | 241.6 | **326.8** | 96.5 | 232.3 | 288.7 | 105.4 |
| parser | Image stream | 243.1 | 297.9 | 74.1 | **371.2** | 267.7 | 108.5 |
| render | ASCII | **225.5** | 108.8 | 80.9 | 136.1 | 32.7 | 113.5 |
| render | Unicode | 197.4 | 146.8 | 164.2 | **215.9** | 41.6 | 149.9 |
| render | Unique graphemes | **147.7** | 49.9 | 74.4 | 104.7 | 62.7 | 109.0 |
| render | CSI-heavy | **131.3** | 56.0 | 53.0 | 104.5 | 21.4 | 88.1 |
| render | Long escapes | 242.2 | **325.9** | 106.9 | 267.6 | 284.6 | 106.0 |
| render | Image stream | 241.0 | 299.8 | 77.4 | **449.5** | 252.9 | 108.7 |

The text logs have terminal control sequences removed for readability.
The TSV files preserve the original extracted rates. To repeat with the
same requested font, use a separate profile with Monaco 11 and run the
following command in Termatica.

```sh
TERMATICA_BENCHMARK_REPETITIONS=3 termatica bench all
```

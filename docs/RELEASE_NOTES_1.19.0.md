# Termatica 1.19.0

Termatica skips a redundant frame before a key echoes, adjusts rendering
during fast log streams and stores plain text more compactly in scrollback.

On one 60 Hz M4 Mac, median Metal key-to-presentation time fell from
39.5 to 20.4 ms. The 95th percentile remained close to 40 ms. During
9,600 lines of changing output, Metal process power fell from 100 to
21 mW. Loaded memory rose from 107 to 114 MiB in that test and fell
from 122 to 100 MiB in the full-history test.

AppKit remains the default. Metal can skip vertical sync on small
keyboard echoes. If you notice tearing, run
`t c set appearance.metalPresentation synchronized`.
An optional `immediate` mode disables sync for all Metal updates.
For smoother scrolling during log floods, disable the redraw limit
with `t c set appearance.adaptiveOutput off`.

[Results and methodology](https://github.com/sebastianmiletic/termatica/tree/v1.19.0/benchmarks/2026-12-29-v1.19.0)

Run `t u` and restart Termatica when convenient.

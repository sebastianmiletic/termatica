# Termatica 1.17.0

Termatica starts the shell while macOS prepares the window. Scrollback
uses less space for short and single-color lines, and clearing history
releases its storage. The renderer draws fixed-pitch ASCII directly
with Core Text and skips unnecessary work in Metal.

On one Apple M4 Mac, median child startup fell from 98.9 to 22.8 ms
and loaded memory fell from 201.1 to 177.9 MiB. Loaded memory remains
higher than the other terminals in this test. Termatica led 58/60
throughput measurements and averaged 150.3 MB/s across five rounds.

The 30-minute four-pane test checked 150,239 snapshots against full
reconstructions. A separate two-minute Metal stress test completed
7,293 frames with no generation reversals.

[Benchmark results](https://github.com/sebastianmiletic/termatica/tree/v1.17.0/benchmarks/2026-12-28-v1.17.0) · [Session tests and limitations](https://github.com/sebastianmiletic/termatica/blob/v1.17.0/benchmarks/2026-12-28-v1.17.0/SESSION.md)

Run `t u` and restart Termatica when ready.

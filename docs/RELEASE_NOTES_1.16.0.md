# Termatica 1.16.0

Large terminal streams now arrive in bounded batches. The decoder scans text
and escape sequences in parallel, and image uploads avoid unnecessary redraws.

Termatica led 24/24 throughput measurements in the first two rounds and
60/60 across all five on one Apple M4 Mac. The five-round geometric mean
was 296.2 MB/s. [See every result and the methodology](https://github.com/sebastianmiletic/termatica/tree/v1.16.0/benchmarks/2026-12-27-v1.16.0).

Run `t b ai`, `t b streaming` or `t b multitasking` for local tests.
Use `t b full` for five comparisons, then `t b history`, `t b compare`
or `t b export csv` to inspect results.

Run `t u` and restart Termatica when ready.

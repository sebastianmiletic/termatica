# Termatica 1.18.0

Termatica stores compact color changes in scrollback, skips identical
frames and draws small AppKit echoes immediately. Metal now picks up
newer output while waiting for a drawable and retries a missed drawable
once.

On one Apple M4, a 16-pane scrollback test used 30.1 MiB, down from
57.0 MiB. With changing output in a full window, AppKit used 184.5 MiB
and Metal used 117.6 MiB. Repeated lines benefited most from skipping
unchanged frames.

AppKit remains the default. For sustained scrolling, try
`t c set appearance.renderer metal`. Switch back with
`t c set appearance.renderer appkit`.

[Session measurements and limitations](https://github.com/sebastianmiletic/termatica/tree/v1.18.0/benchmarks/2026-12-28-v1.18.0)

Run `t u` and restart Termatica when ready.

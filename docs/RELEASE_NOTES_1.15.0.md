# Termatica 1.15.0

Termatica now shows the full terminal immediately during the launch fade. New profiles use a shorter fade. Existing profiles keep their configured duration. Run `t c set motion.launchAnimations off` to turn the fade off independently of tab and split effects.

## Interactive performance

- Prioritize the first update following a keystroke, pace streaming output to the screen and limit updates in inactive panes.
- Share unchanged rows across AppKit and Metal frames. Selection and search highlights now use ranges, and links use sparse cell positions.
- Use smaller reads for interactive PTY traffic, grow buffers on bursts and bound the queue by bytes and chunk count.
- Stop blinking cursors in hidden panes and occluded windows. Reuse Metal pipeline state on the same device.

## Scrollback and verification

- Start new PTYs with usable dimensions and prevent a late Metal completion from revealing a pre-resize frame.
- Fix a crash while viewing scrollback after changing the terminal width. Keep history when new output arrives after resizing. Rows are clipped or padded to fit the new width.
- Correct search navigation in scrolled history.
- Exercise incremental rendering against full snapshots with four terminal views, Unicode, ANSI diffs, simulated typing and resize events.

## Updating

Run `t u check` to check GitHub or `t u` to install the signed universal update. Restart Termatica when ready. Save any work in running shells before quitting. The launch check offers updates when enabled and leaves installation to you.

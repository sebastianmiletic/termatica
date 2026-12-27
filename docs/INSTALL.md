# Download and install

Termatica requires macOS 13 or later. Each release is a universal build that
runs natively on Apple Silicon and Intel Macs.

### DMG (recommended)

1. Download the latest
   [Termatica DMG](https://github.com/sebastianmiletic/termatica/releases/latest/download/Termatica-macOS-universal.dmg).
2. Open `Termatica-macOS-universal.dmg`.
3. Drag `Termatica.app` onto the `Applications` shortcut in the DMG window.
4. Eject the Termatica disk image, then open Termatica from `/Applications`.

### ZIP

1. Download the latest
   [Termatica ZIP](https://github.com/sebastianmiletic/termatica/releases/latest/download/Termatica-macOS-universal.zip).
2. Double-click the ZIP to extract `Termatica.app`.
3. Move `Termatica.app` into `/Applications`, then open it there.

Public builds use one stable certificate-backed application identity so macOS
can preserve protected-folder and other privacy choices across later Termatica
updates. They are not currently Apple-notarized. On the first launch, macOS may
require you to Control-click `Termatica.app`, choose **Open**, and confirm. The
first stable-identity update from an older ad-hoc build can require one final
permission confirmation; later correctly signed updates keep the same identity.

To verify downloads, place
[`SHA256SUMS`](https://github.com/sebastianmiletic/termatica/releases/latest/download/SHA256SUMS)
beside the downloaded files, then run the matching command:

```sh
grep 'Termatica-macOS-universal.dmg$' SHA256SUMS | shasum -a 256 -c -
grep 'Termatica-macOS-universal.zip$' SHA256SUMS | shasum -a 256 -c -
```

After launch, run `t v` in Termatica to print the installed version. Existing
users can check for a newer release with `t u check` and install it with `t u`.

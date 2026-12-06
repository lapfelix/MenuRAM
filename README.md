# MenuRAM

Activity Monitor's **Memory Pressure** graph, as a tiny menu bar icon.

<img src="docs/menu.png" width="330" alt="MenuRAM menu showing memory pressure and the top five processes by memory">

The graph is drawn in the menu bar's own foreground color while pressure is normal, and turns
yellow and red when macOS reports warning or critical pressure, like Activity Monitor does.

| Normal | Warning | Critical |
| :-: | :-: | :-: |
| <img src="docs/normal.png" width="80"> | <img src="docs/warning.png" width="80"> | <img src="docs/critical.png" width="80"> |

Click it to see:

- current memory pressure and level
- memory used, total, and swap
- the five processes using the most memory (physical footprint, same as Activity Monitor's Memory column), updating live while the menu is open
- update frequency (0.5, 1, 2, 5, or 10 seconds; default 10), Launch at Login, and a shortcut to Activity Monitor

## Lightweight by design

- Pure Swift and AppKit. No SwiftUI, no dependencies, ~230 KB universal binary.
- Each sample is two `sysctl` reads (`kern.memorystatus_level` and `kern.memorystatus_vm_pressure_level`) with MIBs resolved once at launch.
- History is a fixed-size ring buffer; the timer gets 10% leeway so macOS can coalesce wakeups.
- A memory-pressure dispatch source records level changes as they happen, between timer ticks.
- The process list is only scanned while the menu is open.
- When the whole graph is at normal pressure it's drawn as a template image, so the system tints it like every other menu bar icon.

On an M-series Mac it uses about 14 MB of memory and effectively 0% CPU at the default 10-second interval.

## Install

Requires macOS 13 or later.

```sh
git clone https://github.com/lapfelix/MenuRAM.git
cd MenuRAM
./scripts/build-app.sh
cp -R build/MenuRAM.app /Applications/
open /Applications/MenuRAM.app
```

The build is ad-hoc signed. Turn on **Launch at Login** from the menu.

## Notes

- The graph shows the same value as Activity Monitor: `100 − kern.memorystatus_level`.
- Without root, macOS only allows reading memory for your own processes, so the top-5 list skips
  system processes owned by other users (e.g. `WindowServer`, `kernel_task`). Activity Monitor uses a
  privileged helper for those.
- `MenuRAM.app/Contents/MacOS/MenuRAM --demo` plays synthetic data that climbs into warning and critical pressure, for screenshots.

## License

MIT

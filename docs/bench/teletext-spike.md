# M0-07 Spike Report: Teletext 2x3 Sub-Pixel Framebuffer

Task: `M0-07` (`DESIGN.md` §8.1, `ROADMAP.md`).

## What was built
- [`tests/bench/teletext_fb.lua`](../../tests/bench/teletext_fb.lua) — Portable 2x3 sub-pixel
  framebuffer using CC:Tweaked teletext block characters (`128..159`), 16-entry reprogrammable
  gradient palette, per-cell 2-color quantization with automatic bit-5 inversion + fg/bg swap,
  clipped rectangle drawing, and dirty-row tracking.
- [`tests/bench/run_teletext_bench.lua`](../../tests/bench/run_teletext_bench.lua) — Runnable
  benchmark drawing a 16-color diagonal gradient + bouncing rectangle on `term` and on any
  attached `monitor` (at scale `1.0` and `0.5`), comparing `full_redraw` vs `dirty_rows`.
- [`tests/unit/bench/teletext_fb_test.lua`](../../tests/unit/bench/teletext_fb_test.lua) — Unit
  tests verifying all 64 2-color 2x3 patterns round-trip exactly, gradient bounds, clipping, and
  dirty-row flushing.

## Measured Results

### CraftOS-PC v2.8.3 (`ComputerCraft 1.112.0`, Lua 5.2, headless)

Command:
```bash
craftos --headless -d /tmp/zx-fb --mount-ro zenix=$PWD \
  --script tests/bench/run_teletext_bench.lua --args "120"
cat /tmp/zx-fb/computer/0/teletext-bench-result.txt
```

| Target | Chars | Sub-px (2x3) | Mode | Frames | Rows blitted | Elapsed (ms) | FPS | ms/frame |
|---|---|---|---|---:|---:|---:|---:|---:|
| `term` | `51x19` | `102x57` | `full_redraw` | 120 | 2,280 | 284 | **422.5** | 2.37 |
| `term` | `51x19` | `102x57` | `dirty_rows` | 120 | 572 | 61 | **1,967.2** | 0.51 |

*(Monitor targets were not measured in CraftOS-PC headless because `periphemu.create(side, "monitor")`
hangs under `--headless`; see `docs/ccapi-notes.md` §5.)*

### Real Minecraft 1.21.1 + CC:Tweaked (terminal + monitor)

Status: **PENDING (human real-game run)**.

Steps to reproduce in-game:
1. Attach an Advanced Monitor (e.g., 8x6) to an Advanced Computer.
2. Run `tests/bench/run_teletext_bench.lua` (default 60 frames; pass `120` for longer runs).
3. Visually confirm the diagonal 16-color gradient and moving white rectangle render cleanly
   without inverted sub-pixel artifacts on both `term` and the monitor.
4. Copy `/teletext-bench-result.txt` to `docs/bench/teletext-bench-result.txt` and record the
   table below.

| Target | Chars | Sub-px (2x3) | Mode | Frames | Rows blitted | Elapsed (ms) | FPS | ms/frame |
|---|---|---|---|---:|---:|---:|---:|---:|
| `term` | pending | - | `full_redraw` | - | - | - | - | - |
| `term` | pending | - | `dirty_rows` | - | - | - | - | - |
| `monitor_0 (scale=1.0)` | pending | - | `full_redraw` | - | - | - | - | - |
| `monitor_0 (scale=1.0)` | pending | - | `dirty_rows` | - | - | - | - | - |
| `monitor_0 (scale=0.5)` | pending | - | `full_redraw` | - | - | - | - | - |
| `monitor_0 (scale=0.5)` | pending | - | `dirty_rows` | - | - | - | - | - |

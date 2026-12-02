# M0-07 Spike Report: Teletext 2x3 Sub-Pixel Framebuffer

Task: `M0-07` (`DESIGN.md` §8.1, `ROADMAP.md`).

## What was built
- [`tests/bench/teletext_fb.lua`](../../../tests/bench/teletext_fb.lua) — Portable 2x3 sub-pixel
  framebuffer using CC:Tweaked teletext block characters (`128..159`), 16-entry reprogrammable
  gradient palette, per-cell 2-color quantization with automatic bit-5 inversion + fg/bg swap,
  clipped rectangle drawing, and dirty-row tracking.
- [`tests/bench/run_teletext_bench.lua`](../../../tests/bench/run_teletext_bench.lua) — Runnable
  benchmark drawing a 16-color diagonal gradient + bouncing rectangle on `term` and on any
  attached `monitor` (at scale `1.0` and `0.5`), comparing `full_redraw` vs `dirty_rows`.
- [`tests/unit/bench/teletext_fb_test.lua`](../../../tests/unit/bench/teletext_fb_test.lua) — Unit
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

### Real Minecraft 1.21.1 + CC:Tweaked 1.122.0 (terminal + 8x6 monitor)

Raw captures (5 runs total):
- Direct computer invocation (60 frames): [`teletext-bench-result.txt`](teletext-bench-result.txt)
  (cold JVM run), [`teletext-bench-result-2.txt`](teletext-bench-result-2.txt),
  [`teletext-bench-result-3.txt`](teletext-bench-result-3.txt)
- Via `monitor monitor_1` redirection (60 frames):
  [`teletext-bench-result-4(ran using monitor instead of direct invocation).txt`](teletext-bench-result-4(ran%20using%20monitor%20instead%20of%20direct%20invocation).txt)
- Via `monitor monitor_1` redirection (120 frames):
  [`teletext-bench-result-5(120).txt`](teletext-bench-result-5(120).txt)

Summary across all 5 runs (`ComputerCraft 1.122.0`, Minecraft 1.21.1, Lua 5.2):

| Target | Chars | Sub-px (2x3) | Mode | Cold Run 1 (FPS / ms) | Warm Direct Runs 2–3 (FPS / ms) | Monitor-Redirect Runs 4–5 (FPS / ms) |
|---|---|---|---|---|---|---|
| `term` (computer) | `51x19` | `102x57` | `full_redraw` | 36.9 / 27.07 ms | **77.5–81.5** / 12.27–12.90 ms | *(redirected to 82x40)* |
| `term` (computer) | `51x19` | `102x57` | `dirty_rows` | 172.4 / 5.80 ms | **508.5–645.2** / 1.55–1.97 ms | *(redirected to 82x40)* |
| `monitor_1` (scale 1.0) | `82x40` | `164x120` | `full_redraw` | 17.1 / 58.45 ms | **25.2–27.7** / 36.12–39.63 ms | **21.9–43.2** / 23.13–45.65 ms |
| `monitor_1` (scale 1.0) | `82x40` | `164x120` | `dirty_rows` | 144.9 / 6.90 ms | **176.0–187.5** / 5.33–5.68 ms | **173.9–384.6** / 2.60–5.75 ms |
| `monitor_1` (scale 0.5) | `164x81` | `328x243` | `full_redraw` | 4.7 / 212.58 ms | **5.3–5.5** / 181.62–189.07 ms | **5.1–6.6** / 150.48–196.61 ms |
| `monitor_1` (scale 0.5) | `164x81` | `328x243` | `dirty_rows` | 44.9 / 22.27 ms | **36.2–43.8** / 22.83–27.60 ms | **60.6–64.1** / 15.60–16.50 ms |

## Takeaways for M8 (Graphics) and M9 (Compositor / `zenixwm`)
1. **Computer terminal (`102x57`) and scale-1.0 8x6 monitor (`164x120`)** easily exceed
   Minecraft's 20 Hz tick rate even on full-frame redraws once Cobalt warms up (77–81 FPS on
   `term`, 22–43 FPS on `82x40` monitor).
2. **Scale-0.5 8x6 monitor (`328x243` = 79,704 sub-pixels / 13,284 cells)** drops to **~5–6.6 FPS**
   on full-frame redraws (~150–213 ms/frame), which is too slow for smooth animation.
3. **Dirty-row flushing is essential and highly effective:** on `328x243`, dirty-row flushing
   jumps from ~5 FPS to **36–64 FPS** (a **7x–12.5x speedup**), comfortably above Minecraft's
   20 Hz tick rate. M8-02 (`/dev/fb*` teletext backend) and M9-02 (`zenixwin` compositor) must
   track dirty regions/rows from day one.
4. **JVM warmup & redirect note:** Run 1 reflects cold Cobalt JIT warmup; subsequent runs are ~2x
   faster. Running via `monitor monitor_1 <script>` redirects `term` to `monitor_1` (`82x40`),
   so both the `term` and `monitor_1 (scale=1.0)` rows benchmarked `82x40` in Runs 4–5.

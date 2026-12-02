# M0-08 Spike Report: Modem Throughput, Latency, Size Limits, and Loss

Task: `M0-08` (`DESIGN.md` §7, `ROADMAP.md`).

## What was built
- [`tests/bench/modem_bench.lua`](../../tests/bench/modem_bench.lua) — Modem benchmark library
  using `kernel/platform/` (zero direct CC globals). Tests binary-safe payload integrity (`0..255`),
  message size limits (`64 B` to `256 KiB`), latency (`64 B` and `1500 B` Ethernet MTU), unpaced
  burst loss (`64`, `200`, `300` frames), and paced windowed throughput (`400` frames, window `32`).
  Supports both single-computer 2-modem loopback (`self`) and 2-computer (`responder` + `sender`)
  topologies.
- [`tests/bench/run_modem_bench.lua`](../../tests/bench/run_modem_bench.lua) — Runnable entry
  script for CraftOS-PC headless and real Minecraft 1.21.1 + CC:Tweaked.
- [`tests/unit/bench/modem_bench_test.lua`](../../tests/unit/bench/modem_bench_test.lua) — 3 unit
  tests verifying payload integrity, wired mock loopback, wireless distance, and packet-loss
  detection.

## Measured Results

### CraftOS-PC v2.8.3 (`ComputerCraft 1.112.0`, Lua 5.2, `periphemu` wired `left -> right`)

- **Distance reported:** `0` (`number`)
- **Size & binary integrity:** All tested sizes (`64 B`–`262,144 B`) passed (`Binary OK = true`).
- **Latency (50 iters):** `64 B` avg `0.10 ms`; `1500 B` avg `0.10 ms`.
- **Bursts (`1500 B`):** `0.0%` loss on `unpaced_64/200/300` and `paced_400_w32`
  (`13,333–16,000` frames/s, `19.5–23.4 MiB/s`).

### Real Minecraft 1.21.1 + CC:Tweaked 1.122.0 (two-computer wired & wireless)

Raw captures (5 runs total under `docs/bench/M0-08-modemtestss/`):
- Wired (2 directions, distance `7` blocks):
  [`modem-bench-result-comp1-wired.txt`](M0-08-modemtestss/modem-bench-result-comp1-wired.txt),
  [`modem-bench-result-comp2-wired.txt`](M0-08-modemtestss/modem-bench-result-comp2-wired.txt)
- Wireless (2 directions, distance `5` blocks):
  [`modem-bench-result-comp1-wireless.txt`](M0-08-modemtestss/modem-bench-result-comp1-wireless.txt),
  [`modem-bench-result-comp2-wireless.txt`](M0-08-modemtestss/modem-bench-result-comp2-wireless.txt)
- Wireless (longer range, distance `27.0185` blocks):
  [`modem-bench-result-comp1-wireless-32b.txt`](M0-08-modemtestss/modem-bench-result-comp1-wireless-32b.txt)

| Run | Medium | `distance` (`type`) | Max Size / Binary OK | Avg RTT `64 B` / `1500 B` | `unpaced_200` Loss | `unpaced_300` Result | `paced_400_w32` (FPS / KiB/s / Loss) |
|---|---|---|---|---|---|---|---|
| `comp1-wired` | Wired | `7` (`number`) | `262,144 B` / `true` | `0.64 ms` / `3.76 ms` | `0.0%` (`6,667` fps) | **Timeout** (`0/300`, queue overflow) | **5,479.5 fps** / **8,026.5 KiB/s** / `0.0%` |
| `comp2-wired` | Wired | `7` (`number`) | `262,144 B` / `true` | `0.60 ms` / `4.90 ms` | `0.0%` (`4,082` fps) | **Timeout** (`0/300`, queue overflow) | **2,614.4 fps** / **3,829.7 KiB/s** / `0.0%` |
| `comp1-wireless` | Wireless | `5` (`number`) | `262,144 B` / `true` | `0.80 ms` / `5.04 ms` | `0.0%` (`5,128` fps) | **Timeout** (`0/300`, queue overflow) | **3,773.6 fps** / **5,527.7 KiB/s** / `0.0%` |
| `comp2-wireless` | Wireless | `5` (`number`) | `262,144 B` / `true` | `0.34 ms` / `2.96 ms` | `0.0%` (`7,407` fps) | **Timeout** (`0/300`, queue overflow) | **10,810.8 fps** / **15,836.1 KiB/s** / `0.0%` |
| `comp1-wireless-32b` | Wireless | `27.0185` (`number`) | `262,144 B` / `true` | `0.76 ms` / `5.30 ms` | `0.0%` (`4,000` fps) | **Timeout** (`0/300`, queue overflow) | **4,301.1 fps** / **6,300.4 KiB/s** / `0.0%` |

## Takeaways for M6 (TCP/IP) and M7 (WiFi)
1. **The 256-event queue cap is the real bottleneck for packet loss:** On every single run (wired
   and wireless), `unpaced_64` and `unpaced_200` achieved **0.0% loss**, while `unpaced_300`
   overflowed the receiver's 256-event queue (`docs/ccapi-notes.md` §7), silently tail-dropping
   frames #257–300 **and** the trailing `burst_end` control frame. Adding a simple 32-frame pacing
   window (`paced_400_w32`) eliminated loss completely (`0.0%`) while sustaining **3.8–15.8 MiB/s**
   (`2,614–10,811` 1500 B frames/s).
   - **Design rule for M6:** Keep default TCP `rwnd`/`cwnd` well below 256 packets (e.g. 32–64
     packets max) and drain `modem_message` events every scheduler tick.
2. **Binary Ethernet framing is rock-solid:** All sizes up to `262,144` bytes (174x the 1500 B MTU)
   passed byte-for-byte binary verification (`0..255`) on both wired and wireless modems.
3. **Sub-tick latency:** Two-computer RTT is `0.34–0.80 ms` for `64 B` and `2.96–5.30 ms` for
   `1500 B` (well below Minecraft's 50 ms tick), independent of distance while in range.
4. **Distance field:** Both wired (`7`, integer block distance) and wireless (`5`, `27.0185...`,
   float Euclidean distance) report `distance` as a `number` in real CC:Tweaked 1.122.0. Wireless
   distance directly supports simulated RSSI and roaming decisions in M7.

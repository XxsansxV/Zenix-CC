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

Command:
```bash
craftos --headless -d /tmp/zx-modem --mount-ro zenix=$PWD \
  --script tests/bench/run_modem_bench.lua
cat /tmp/zx-modem/computer/0/modem-bench-result.txt
```

- **Distance reported:** `0` (`number`)
- **Size & binary integrity:** All tested sizes (`64`, `512`, `1500`, `4096`, `16384`, `65536`,
  `131072`, `262144` bytes) transmitted, received, and passed byte-for-byte binary verification
  (`0..255`).
- **Latency (50 iters):** `64 B` avg `0.10 ms` (min `0`, max `1`); `1500 B` avg `0.10 ms`
  (min `0`, max `1`).
- **Burst throughput & loss (1500 B Ethernet MTU):**

| Burst | Sent | Received | Loss (%) | Elapsed (ms) | Frames/s | KiB/s |
|---|---:|---:|---:|---:|---:|---:|
| `unpaced_64` | 64 | 64 | 0.0% | 4 | 16,000.0 | 23,437.5 |
| `unpaced_200` | 200 | 200 | 0.0% | 13 | 15,384.6 | 22,536.1 |
| `unpaced_300` | 300 | 300 | 0.0% | 19 | 15,789.5 | 23,129.1 |
| `paced_400_w32` | 400 | 400 | 0.0% | 30 | 13,333.3 | 19,531.2 |

*(CraftOS-PC does not enforce CC:Tweaked's 256-event queue cap or Minecraft server tick latency;
real-mod measurements are required below.)*

### Real Minecraft 1.21.1 + CC:Tweaked (wired and wireless)

Status: **PENDING (human real-game run)**.

#### How to reproduce in-game
- **Option A — Two computers (recommended; measures real RTT, wired & wireless distance):**
  1. Connect two Advanced Computers with **wired modems + networking cable** (and repeat with
     **wireless modems** separated by e.g. 10–30 blocks).
  2. On Computer B: `tests/bench/run_modem_bench.lua responder [side]`
  3. On Computer A: `tests/bench/run_modem_bench.lua sender [side]`
  4. Copy `/modem-bench-result.txt` from Computer A to `docs/bench/modem-bench-wired.txt` (and
     `docs/bench/modem-bench-wireless.txt`).
- **Option B — Single computer with 2 modems:**
  1. Attach two wired modems (connected by cable) or two wireless modems to one computer.
  2. Run `tests/bench/run_modem_bench.lua self [tx_side] [rx_side]`.
  3. Copy `/modem-bench-result.txt` to `docs/bench/modem-bench-wired.txt` (or `-wireless.txt`).

| Medium | Max Size | Binary OK | `distance` | Avg RTT (1500 B) | `unpaced_300` Loss | `paced_400_w32` (FPS / KiB/s / Loss) |
|---|---:|---|---|---|---|---|
| Wired | pending | - | - | - | - | - |
| Wireless | pending | - | - | - | - | - |

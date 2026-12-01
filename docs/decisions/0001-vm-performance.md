# 0001 - VM performance gate (RV32I interpreter spike)

Status: accepted (GO for M5 — pure Lua RV32IM VM; approved by project maintainer)
Task: M0-06
Date: 2026-12-01
Author: Antigravity (emulator baseline) & XxsansxV (real-game run and GO decision)

## Context
`DESIGN.md` section 4.2 specifies a preemptible RV32IM emulator written in Lua to run compiled C
programs (Tier T2) with true `fork()`. `DESIGN.md` section 4.3 identifies VM speed inside
CC:Tweaked's Cobalt Lua VM as a critical risk and requires a benchmark spike in M0 before M5
begins.

To measure baseline performance without guessing, we built a minimal RV32I interpreter and three
verified RV32I machine-code workloads in `tests/bench/rv32_bench.lua` (runnable via
`tests/bench/run_rv32_bench.lua`):

- `alu_sum`: tight integer accumulation + countdown branch (`ADD`, `ADDI`, `BNE`; 600,003 insns).
- `mem_sweep`: 256-word RAM fill + 400-round read/sum (`SW`, `LW`, `ADDI`, `ADD`, `BLT`, `BNE`;
  514,629 insns).
- `xorshift32`: 100,000-iteration bitwise PRNG (`SLLI`, `SRLI`, `XOR`, `ADDI`, `BNE`; 800,002
  insns).

Each workload is executed in budgeted slices of 10,000 instructions with cooperative yields via
`kernel/platform/` (`queue`/`pull`) between slices, in two modes:

1. `interpret`: fetch 32-bit word and decode fields on every instruction.
2. `decoded_cache`: decode each PC once into a cached Lua table and execute from cache.

## Measured results

### CraftOS-PC v2.8.3 (`ComputerCraft 1.112.0`, native C Lua 5.2)

Command:
```bash
craftos --headless -d /tmp/zx-rv32 --mount-ro zenix=$PWD \
  --script tests/bench/run_rv32_bench.lua
```

Two consecutive runs (Linux host, slice budget = 10,000 instructions, all results verified `PASS`):

| Workload | Mode | Instructions | Slices | Run 1 (ms / kIPS) | Run 2 (ms / kIPS) |
|---|---|---:|---:|---:|---:|
| `alu_sum` | `interpret` | 600,003 | 61 | 662 ms / 906.3 kIPS | 670 ms / 895.5 kIPS |
| `mem_sweep` | `interpret` | 514,629 | 52 | 548 ms / 939.1 kIPS | 547 ms / 940.8 kIPS |
| `xorshift32` | `interpret` | 800,002 | 81 | 813 ms / 984.0 kIPS | 766 ms / 1,044.4 kIPS |
| `alu_sum` | `decoded_cache` | 600,003 | 61 | 237 ms / 2,531.7 kIPS | 149 ms / 4,026.9 kIPS |
| `mem_sweep` | `decoded_cache` | 514,629 | 52 | 289 ms / 1,780.7 kIPS | 163 ms / 3,157.2 kIPS |
| `xorshift32` | `decoded_cache` | 800,002 | 81 | 427 ms / 1,873.5 kIPS | 233 ms / 3,433.5 kIPS |

Observations from CraftOS-PC:
- Naive `interpret` runs at ~0.9–1.0 MIPS.
- Simple per-PC `decoded_cache` runs at ~1.8–4.0 MIPS (~2x–4x speedup) without any Lua code
  generation (`load`) yet.
- CraftOS-PC uses a native C Lua 5.2 VM, which is substantially faster than CC:Tweaked's JVM-based
  Cobalt VM; **CraftOS-PC numbers alone cannot decide M5.**

### Real Minecraft 1.21.1 + CC:Tweaked (Cobalt JVM)

Raw capture: `docs/bench/rv32-bench-result.txt`.
Host: `ComputerCraft 1.122.0 (Minecraft 1.21.1) | Lua: Lua 5.2`, slice budget = 10,000 instructions.

| Workload | Mode | Instructions | Slices | Elapsed (ms) | Speed (kIPS) | Verified |
|---|---|---:|---:|---:|---:|---|
| `alu_sum` | `interpret` | 600,003 | 61 | 2,167 | 276.9 | PASS |
| `mem_sweep` | `interpret` | 514,629 | 52 | 1,876 | 274.3 | PASS |
| `xorshift32` | `interpret` | 800,002 | 81 | 2,929 | 273.1 | PASS |
| `alu_sum` | `decoded_cache` | 600,003 | 61 | 815 | 736.2 | PASS |
| `mem_sweep` | `decoded_cache` | 514,629 | 52 | 756 | 680.7 | PASS |
| `xorshift32` | `decoded_cache` | 800,002 | 81 | 1,614 | 495.7 | PASS |

Observations from real Minecraft 1.21.1 + CC:Tweaked 1.122.0 (Cobalt):
- Naive `interpret` sustains **273–277 kIPS** (~3.5x slower than CraftOS-PC C Lua, zero yield
  timeouts).
- Simple per-PC `decoded_cache` sustains **496–736 kIPS** (~1.8x–2.7x speedup over `interpret`,
  roughly 0.5–0.74 MIPS), with ~13–36 ms per 10,000-instruction slice.
- This is well above the ~100–200 kIPS threshold for interactive C utilities, before any
  `load()`-based basic-block translation (M5-06).

## Decision
**Accepted: GO for M5 using a pure-Lua RV32IM VM (`DESIGN.md` section 4.3, Option 1).**

- Proceed with the pure-Lua RV32IM interpreter in M5-02 using decoded-instruction caching from the
  start (avoiding redundant per-instruction bitfield extraction).
- Keep `load()`-based basic-block translation in M5-06 as a follow-up optimization pass (not a
  blocker for M5 bring-up).
- No companion Minecraft mod (Option 2) is needed, and Tier T2 (C ABI + true `fork()`) remains in
  scope (rejecting Option 3).

## Alternatives considered
1. **Pure Lua RV32IM interpreter + decoded cache / `load()` block translator** (`DESIGN.md` 4.3.1):
   Zero extra mod dependencies; runs on any vanilla CC:Tweaked 1.21.1 server.
2. **Companion Minecraft mod providing a native RV32 peripheral** (`DESIGN.md` 4.3.2):
   Near-native speed, but adds a custom Java mod dependency we must build and maintain.
3. **Descope T2 (no C ABI / VM; Lua-only POSIX)** (`DESIGN.md` 4.3.3):
   Simplest, but gives up unmodified C programs and true `fork()`.

## Verified / not verified
- **Verified (CraftOS-PC v2.8.3):**
  - `tools/run-tests` passes all 54 unit tests, including 6 RV32I correctness/budget tests in
    `tests/unit/bench/rv32_bench_test.lua`.
  - `tests/bench/run_rv32_bench.lua` ran twice in CraftOS-PC headless; all 6 workload/mode pairs
    verified `PASS`.
- **Verified (Real Minecraft 1.21.1 + CC:Tweaked 1.122.0):**
  - `tests/bench/run_rv32_bench.lua` ran on an in-game computer (`docs/bench/rv32-bench-result.txt`);
    all 6 workload/mode pairs verified `PASS` with zero yield timeouts.
- **Not verified:**
  - Full RV32IM (`M` multiply/divide extension), byte/halfword loads/stores, paged memory overhead,
    and `load()` basic-block translation (all scoped to M5-02 / M5-06).

## Consequences
- **M0-06** is complete (`[x]` in `ROADMAP.md`) and **M5** (RV32IM VM + C ABI + true `fork()`) is
  cleared to proceed in pure Lua without a companion mod.
- `tests/bench/rv32_bench.lua` gives M5-02 and M5-06 a reproducible baseline to compare against.
